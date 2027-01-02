import { spawn, spawnSync, which, type ChildProcess } from "std:child_process";
import {
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  readSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { constants } from "std:os";
import { basename, dirname, join, relative, resolve, sep } from "std:path";
import { parseArgs } from "std:util";
import { bodyOf, type Arenas, type Instance } from "./arenas.fsh";
import { C_KEYWORDS } from "./check.fsh";
import { formatEffectsReport, inferEffects } from "./effects.fsh";
import { linkMachOFiles, validateFishLinkerFlags } from "./macholink.fsh";
import { codegenChecked, codegenCheckedWithSink } from "./codegen.fsh";
import {
  demangled,
  helperName,
  namesFrom,
  namesText,
  plainName,
} from "./demangle.fsh";
import {
  formatCrashJson,
  formatCrashText,
  symbolicateCrash,
} from "./crash.fsh";
import {
  compilerFingerprint,
  finalizeUnitManifest,
  irDefinedSymbols,
  linkableExternalSymbols,
  loadUnitManifest,
  prepareManifestUnits,
  selectManifestObjects,
  writeUnitManifest,
  type PreparedUnitInfo,
  type UnitManifestFlags,
} from "./unitmanifest.fsh";
import {
  bisectBench,
  defaultNoiseRules,
  formatBisectJson,
  formatBisectText,
} from "./bisect.fsh";
import { analyze, expanded, sourced } from "./analysis.fsh";
import {
  buildFor,
  fileCosts,
  formatFiles,
  formatFunctions,
  formatMemory,
  formatTimings,
  formatUsage,
  FRONT_END,
  functionCosts,
  NATIVE_STAGES,
  newCompilation,
  newFunctionTimings,
  newSession,
  newTimings,
  objectsNote,
  partEnd,
  partStart,
  stageEnd,
  stageStart,
  STOP_STAGES,
  stopAfter,
  type BuildFlag,
  type BuildInfo,
  type Compilation,
  type Peaks,
  type Reading,
  type Session,
  type Tables,
  type Timings,
} from "./compilation.fsh";
import { codemodPaths } from "./codemod.fsh";
import {
  affectedTests,
  liveEligible,
  liveHarnessMain,
  LiveTestProcess,
  reportLiveResults,
  type AffectedTests,
} from "./livetest.fsh";
import { expandFile } from "./expand.fsh";
import { cachedSession, scriptedSession } from "./mathlib.fsh";
import { reduceProgram } from "./reduce.fsh";
import {
  catalogued,
  CompileError,
  copyNames,
  diagnosticsJson,
  formatError,
  githubAnnotations,
  locate,
  movedOffset,
  placeOf,
  sourceOf,
  type Names,
  type Source,
} from "./diag.fsh";
import { load, type Loaded, type RustCrate } from "./modules.fsh";
import {
  formatBoundariesJson,
  formatBoundariesText,
  inspectBoundaries,
} from "./boundaries.fsh";
import {
  computePackageInterfaceHashFromDir,
  formatCompilerPackageGraphJson,
  formatCompilerPackageGraphText,
  generateWorkspacePlan,
  parseWorkspaceCache,
  planPackageRebuild,
  serializeWorkspaceCache,
  verifyCompilerSplit,
  type PackageCacheEntry,
  type PackageFingerprint,
  type PackageNode,
  type RebuildPlan,
  type WorkspacePackageGraph,
} from "./pkg_split.fsh";
import {
  drawTree,
  graphOf,
  localDependency,
  outdatedDependencies,
  packageLinks,
  resolvePackages,
  rustDependencyLine,
  updateLock,
  type Graph,
  type Package as FishPackage,
} from "./dependencies.fsh";
import {
  checkVendored,
  defaultVendorDir,
  vendorDependencies,
} from "./vendor.fsh";
import { validCrate } from "./rust.fsh";
import {
  auditLoaded,
  auditReport,
  committedLock,
  markChanges,
} from "./unsafeaudit.fsh";
import {
  capabilityReport,
  formatReport as formatCapabilities,
  readReport as readCapabilities,
  reportDiff as capabilitiesDiff,
} from "./capabilities.fsh";
import {
  advisoryWarnings,
  auditLock,
  auditNpm,
  auditReport as auditAdvisories,
  lockDirFor,
  npmAdvisoryWarnings,
  runAuditFix,
  type Audit as AdvisoryAudit,
} from "./advisories.fsh";
import {
  tsImportsOf,
  workspaceAbove,
  workspaceOf,
  type Member,
  type Workspace,
  loadManifest,
} from "./workspace.fsh";
import {
  checkCompatible,
  pack,
  prepare,
  prepareYank,
  submit,
  unsafeDependencies,
  upload,
  yankOnServer,
} from "./publish.fsh";
import { dist } from "./dist.fsh";
import {
  chosenRegistry,
  info,
  openIndex,
  registryUrl,
  search,
  sparseBase,
  useRegistry,
} from "./registry_index.fsh";
import {
  redactSecret,
  removeRegistryToken,
  saveRegistryToken,
} from "./registry_auth.fsh";
import {
  formatVersion,
  parseRange,
  parseVersion,
  maxSatisfying,
  type Version,
} from "./semver.fsh";
import {
  dependencies as npmDependencies,
  dependencyNotes,
  packageIdentity,
} from "./deps.fsh";
import { TEMPLATES, templateFor } from "./templates.fsh";
import {
  createPackage,
  type Edition,
  fieldError,
  findManifest,
  type LintLevel,
  MANIFEST,
  NAME_RULE,
  type BuildProfile,
  parseToml,
  type PathAlias,
  pinnedToolchain,
  readManifest,
  type RustDependency,
  type Script,
  scriptsIn,
  vacant,
  validName,
  versionForm,
  withDependency,
  withoutDependency,
  type Dependency,
  type Manifest,
} from "./manifest.fsh";
import { parse, parseWithComments, type Span, type Stmt } from "./parser.fsh";
import type { Ids } from "./nodes.fsh";
import { addonOf } from "./addon.fsh";
import {
  binaryNameOf,
  NPM_PLATFORMS,
  prebuildRelPath,
  validNpmName,
  writeNpmPackage,
  type NpmPackageMeta,
} from "./npm.fsh";
import { pythonOf, PYTHON_SHIM_C } from "./python.fsh";
import { PG_PANIC_HOOK, pgExtensionOf } from "./pgext.fsh";
import { componentOf } from "./component.fsh";
import { wasmUiOf } from "./wasm_ui.fsh";
import { JNI_SHIM_C, mobileOf, typeName, type Mobile } from "./mobile.fsh";
import { desktopBundleOf, resolveAppSpec } from "./desktop.fsh";
import {
  bareMetalRefusal,
  boardSource,
  linkerScript,
  startupShim,
} from "./mcu.fsh";
import {
  attachStdImage,
  bundledStdImagePath,
  writeStdCheckImage,
  type StdCheckImage,
} from "./std_image.fsh";
import {
  DEFAULT_UNIKERNEL_ARENA,
  unikernelBoardSource,
  unikernelLinkerScript,
  unikernelRefusal,
  unikernelStartupShim,
} from "./unikernel.fsh";
import { bundleKept, NPM_MARK, npmPartsIn, type NpmPart } from "./bundle.fsh";
import { JS_NATIVE } from "./js_native.fsh";
import {
  BROTLI_NATIVE,
  brotliStub,
  HOTPATCH_NATIVE,
  IMAGE_NATIVE,
  imageStub,
  NATIVE,
  nativeCoreSource,
  PIXELS_NATIVE,
  SQLITE_NATIVE,
  TLS_NATIVE,
  tlsStub,
  UNICODE_NATIVE,
  usesCRuntimeUnit,
  WASM_NATIVE,
  ZLIB_NATIVE,
  ZONES_NATIVE,
  ZSTD_NATIVE,
  zstdStub,
} from "./native.fsh";
import {
  copyRuntimeUnitOverrides,
  fishRuntimeUnits,
  parseRuntimeUnitFlags,
  runtimeUnitCacheKey,
  type RuntimeUnitOverride,
} from "./runtime_units.fsh";
import { elfArm64ObjectOf, elfX86_64ObjectOf } from "./elf.fsh";
import { refuse } from "./irread.fsh";
import { machoX86_64ObjectOf, objectOf } from "./macho.fsh";
import { buildMirUnit, type MirUnit } from "./mir.fsh";
import { evaluate } from "./eval.fsh";
import {
  cachedObjects,
  files,
  FISH_RUNTIME_UNIT,
  MATH_RUNTIME,
  NATIVE_UNIT,
  mathObjects,
  mathObjectsAsync,
  mathUnits,
  objectAsync,
  objectPath,
  sourceRoot,
  StreamingClangPool,
  unitText,
  type BuildSession,
  type Unit,
} from "./mathlib.fsh";
import type {
  EmittedUnit,
  StreamResult,
  UnitSink,
} from "./streamunits.fsh";
import { RUNTIME } from "./runtime.fsh";
import {
  ALLOCATORS,
  cacheDir,
  copyTarget,
  dockerfile,
  isBareMetal,
  isUnikernel,
  dockerfilePath,
  findAllocator,
  findBrotli,
  findFuzzerClang,
  findImageCodecs,
  findOpenSsl,
  findZstd,
  fuzzerTarget,
  hostTarget,
  hostTriple,
  icfFlags,
  forTarget,
  instrumented,
  isLambda,
  isWasm,
  isWindows,
  linkerFlags,
  parseLtoMode,
  PGO_INSTRUMENT,
  reproducibleFlags,
  pgoUse,
  resolveTarget,
  sanitizedTarget,
  sizeTarget,
  cpuTarget,
  staticTarget,
  testImage,
  thinLtoCacheDir,
  thinLtoCompileFlags,
  thinLtoLinkFlags,
  threading,
  validateThinLto,
  vendoredFlags,
  withFlags,
  type Container,
  type Target,
  type ThinLtoCheck,
} from "./target.fsh";
import { browserFiles, loader } from "./wasi.fsh";
import { foldIdenticalFunctions } from "./fold.fsh";
import { zipped } from "./serverless.fsh";
import {
  type Excluded,
  fishFiles,
  formatPaths,
  formatStdin,
  printed,
  rewrite,
  unifiedDiff,
} from "./fmt.fsh";
import {
  installMergeDriver,
  mergeDriverConfigSnippet,
  runMergeDriver,
} from "./merge_driver.fsh";
import { EXERCISES, exerciseText, FOLDER } from "./learn.fsh";
import {
  derivedOf,
  describe,
  hostOs,
  learnRun,
  profileFor,
  type Allowed,
  type SandboxOs,
} from "./sandbox.fsh";
import {
  parseSandboxCapability,
  SANDBOX_CAPABILITIES,
  type SandboxCapability,
} from "./isolation.fsh";
import { planAll, queriesOf, type PlannedQuery } from "./dbcheck.fsh";
import {
  cancelWorkflow,
  formatCancelJson,
  formatCancelText,
  formatListJson,
  formatListText,
  formatRetryJson,
  formatRetryText,
  formatShowJson,
  formatShowText,
  listWorkflows,
  retryWorkflow,
  showWorkflow,
} from "./durable_cli.fsh";
import {
  extractI18nCatalogs,
  formatExtractJson,
  formatExtractText,
} from "./i18n.fsh";
import {
  checkEnvFile,
  envReport,
  formatEnvReport,
  resolveEnvFormat,
} from "./envref.fsh";
import {
  emitDeployTarget,
  extractDeployPlan,
  formatDeployStdout,
  parseDeployTarget,
  writeDeployFiles,
  type DeployOptions,
} from "./deploy.fsh";
import {
  commandNamed,
  completionScript,
  flagSuggestion,
  helpOf,
  notACommand,
  overview,
  usageOf,
  VERSION,
} from "./commands.fsh";
import {
  documented,
  indexPage,
  modulePage,
  pageName,
  type Documented,
} from "./docs.fsh";
import { displayFixPath, fixClones, fixHint, fixProgram } from "./fix.fsh";
import { benchHarnessMain, liftBenches, type Bench } from "./benches.fsh";
import {
  checkEnvironmentMatch,
  compareBenchRuns,
  currentBenchEnvironment,
  exceedsFailAbove,
  formatBenchComparison,
  formatBenchLine,
  loadBenchBaseline,
  parseHarnessRecords,
  resolveBaselineName,
  saveBenchBaseline,
  type BenchBuildMode,
  type SavedBenchBaseline,
} from "./bench_compare.fsh";
import {
  formatReproducer,
  fuzzHarnessImports,
  fuzzHarnessMain,
  liftFuzz,
  shellQuote,
  type FuzzTarget,
} from "./fuzz.fsh";
import { Index } from "./navigate.fsh";
import { Importable } from "./completion.fsh";
import {
  complete as members,
  explainChecked,
  serveLsp,
  typeAt,
  typedText,
  type Completed,
  type Held,
} from "./lsp.fsh";
import { serveMcp } from "./mcp.fsh";
import { firstLine, git } from "./git.fsh";
import { createHash } from "std:crypto";
import {
  directive,
  fix,
  importsOf,
  migrations,
  unsuppressedHits,
  type Hit,
  projectInterfaceScopes,
  type Imported,
  type InterfaceScope,
  type TsOptions,
} from "./migrate.fsh";
import { tsOptions } from "./tsconfig.fsh";
import { RULES } from "./suppress.fsh";
import { explainRule, ruleList } from "./lintrules.fsh";
import { needlessIn, withEdits } from "./needless.fsh";
import { rewriteTruthinessInText, truthinessHits } from "./port_truthiness.fsh";
import {
  analyzeTsOwnershipFile,
  collectTsOwnershipFiles,
  formatOwnershipHuman,
  formatOwnershipJson,
  type OwnershipHit,
} from "./ts_ownership.fsh";
import {
  checkTsProject,
  formatTsCheckHuman,
  formatTsCheckJson,
  isAutoTsCheckTarget,
} from "./ts_check.fsh";
import {
  keepCompiler,
  keepFailed,
  keepShardTimes,
  keepTimes,
  parseShard,
  parseSimSeed,
  readFailed,
  readTimes,
  shardOf,
  slowestFirst,
  type TestKey,
} from "./testcache.fsh";
import {
  selectTestsSince,
  validateSinceCommit,
  type SinceSelection,
} from "./testsince.fsh";
import {
  dependencies,
  expectedErrorsIn,
  hideMains,
  harnessImports,
  harnessMain,
  liftTests,
  partitionReleaseTests,
  profilesOf,
  runDefaults,
  runTests,
  snapshotsOf,
  stopTests,
  testFunctions,
  testNamesIn,
  testReleasesIn,
  withoutExpected,
  type ExpectedError,
  testsListedIn,
  type Outcome,
  type ReleaseRuns,
  type RunOptions,
  type Test,
} from "./tests.fsh";
import {
  githubCompileSummary,
  githubStepSummary,
  testReport,
  writeGithubStepSummary,
} from "./testreport.fsh";
import {
  savedLine,
  saveSnapshots,
  skippedInlineLines,
  stageSnapshots,
} from "./snapshots.fsh";
import {
  checkRules,
  formatRanking,
  formatRuleCheck,
  rank,
  readPlan,
  type Plan,
} from "./rank.fsh";
import {
  convergePort,
  DEFAULT_CONVERGE_STEPS,
  formatConverge,
  formatPort,
  portTests,
  skeleton,
} from "./port.fsh";
import {
  DEFAULT_EQUIV_SAMPLES,
  DEFAULT_EQUIV_SEED,
  equivPassed,
  equivPort,
  formatEquiv,
} from "./port_equiv.fsh";
import { formatSketch, sketch } from "./sketch.fsh";
import { formatTrial, trial } from "./trial.fsh";
import { formatUnused, unused } from "./unused.fsh";
import { formatNodeCoverage, nodeCoverage } from "./nodestd.fsh";
import { dependencyApis, formatDependencyApis } from "./depapi.fsh";
import { compareRuns } from "./compare.fsh";
import {
  compare,
  formatComparison,
  formatComparisonMarkdown,
  formatProfile,
  formatReadiness,
  formatReport,
  formatReportMarkdown,
  profileRanking,
  readiness,
  readReport,
  ruleFeatures,
  sources,
  survey,
  worse,
  type Report as SurveyReport,
} from "./survey.fsh";
import { surveyHtml } from "./surveyhtml.fsh";
import { explain, explainAll } from "./codes.fsh";
import { liftHelp } from "./lifts.fsh";
import { functionsIn, lineRange } from "./explain.fsh";
import { fishDeclarations } from "./dts.fsh";
import {
  breakingChanges,
  diffOpenapiDocs,
  formatOpenapiDiff,
  openapiDiffJson,
} from "./breaking.fsh";
import { replaysOf, testFile, type Replay } from "./tracetest.fsh";
import { stubsSource } from "./apistubs.fsh";
import { schemaImportSource } from "./schemaimport.fsh";
import { protoSchemaFromFile } from "./proto.fsh";
import { parseYaml } from "./yaml.fsh";
import {
  infoOf,
  jsonSchemaOf,
  leftOutWarning,
  opaqueAuthWarning,
  openapiOf,
  operationsOf,
  type LeftOut,
  type OpaqueMiddleware,
} from "./openapi.fsh";
import { mockDocument, mockServer, unservable } from "./mock.fsh";
import {
  exploredAsm,
  exploredIr,
  explorePage,
  explorePagePath,
  exploreServer,
  type Explored,
} from "./explore.fsh";
import { scenarioOf, unrunnable, writeLoadProgram } from "./load.fsh";
import { clientOf, typesOf } from "./client.fsh";
import { bindHeader, type Bound } from "./bindc.fsh";
import { bindCrate } from "./bindrust.fsh";
import { compareC, portCFile, portNotes } from "./portc.fsh";
import { doctor } from "./doctor.fsh";
import { cmakeConfig, pkgConfig } from "./libfiles.fsh";
import {
  ABI_MANIFEST_EXT,
  createAbiManifest,
  extractAbiSurface,
  generateConsumerBinding,
  generateLibraryShim,
  isSafePackageName,
  resolvedAbiTriple,
  serializeAbiManifest,
  sha256File,
  validateAbiPackage,
  validatePrebuiltBuildFlags,
  type AbiLinkKind,
  type AbiManifest,
} from "./abi.fsh";
import { heapDiffFiles } from "./heap.fsh";
import { toolchainBinary, upgrade } from "./upgrade.fsh";
import {
  cacheUsage,
  cleanObjects,
  scratchDir,
  sizeText,
  sweepScratch,
} from "./objectcache.fsh";
import {
  command,
  COMMANDS,
  complete,
  entries,
  evalProgram,
  loadEntries,
  mergeTop,
  program,
  REPL_VALUE,
  richCode,
  savedProgram,
  shown,
  thrownBy,
  typeExpression,
  without,
  type Entry,
  type ReplState,
} from "./repl.fsh";
import {
  answered,
  completion,
  cursorOf,
  displayed,
  executeOf,
  failure,
  inspection,
  install,
  Kernel,
  readConnection,
  type Message,
} from "./jupyter.fsh";
import { LineReader } from "./lineedit.fsh";
import {
  comptimeBody,
  ComptimeHost,
  comptimeTest,
  display,
  runProgram,
  type OutputLine,
} from "./comptime.fsh";
import type { InstanceId } from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import {
  cEnumMembers,
  literalText,
  type LiteralType,
  type Type,
  type Typing,
  shortened,
  fullDigest,
} from "./typing.fsh";
import { rustShim, type Shim } from "./rustshim.fsh";
import { Functions, split } from "./split.fsh";
import {
  allocators,
  allocs,
  allocsDiff,
  allocsJson,
  formatAllocs,
  readAllocs,
} from "./allocs.fsh";
import {
  formatLayouts,
  laidOutCheck,
  layoutsJson,
  layoutsOf,
  probedType,
  probing,
} from "./typelayout.fsh";
import {
  binaryFunctions,
  bloat,
  bloatDiff,
  bloatJson,
  bloatWhyJson,
  formatBloat,
  formatBloatWhy,
  irFunctions,
  readBloat,
  type Sized,
} from "./bloat.fsh";
import { bloatWhyOf } from "./bloatwhy.fsh";
import { LLDB_RULES, withDebugInfo } from "./debuginfo.fsh";
import {
  buildSampleProfile,
  decodePprof,
  formatSampleCoverage,
  rewriteIrForSamplePgo,
  type DecodedPprof,
} from "./sample_pprof.fsh";
import {
  buildLldbArgs,
  diagnoseAttachError,
  findSplitDebugInfo,
  parseDebugMode,
  preflightAttach,
  processBinaryPath,
  readYamaPtraceScope,
  validateDebugTarget,
  type DebugInfoResult,
} from "./debug.fsh";
import { coverageReport, parseMinCoverage, withCoverage } from "./coverage.fsh";
import { mutantsIn, mutated } from "./mutate.fsh";
import { emitC } from "./cgen.fsh";
import { irToBitcode } from "./bitcode.fsh";
import {
  compileGpuIrToPtx,
  compileGpuIrToSpirvObj,
  emitGpuModule,
  type GpuTarget,
} from "./gpu.fsh";
import { jsModule, type JsModule } from "./jsgen.fsh";
import { islandsBundleOf } from "./islands.fsh";
import {
  listening,
  nextChanges,
  received,
  SETTLE_MS,
  snapshot,
  watchedFiles,
  watchProgram,
  type PatchResult,
  type Rebuilt,
} from "./watch.fsh";
import {
  buildPatchIr,
  classifyHotPatch,
  compilePatchLibrary,
  snapshotProgram,
  type HotPatchSnapshot,
} from "./hotpatch.fsh";
import {
  develop,
  HANDLERS_C,
  HOST_C,
  hostSource,
  stateShapes,
  type Handlers,
} from "./dev.fsh";
import {
  cachedScript,
  keepScript,
  scriptBuildPath,
  sha256,
} from "./scripts.fsh";
import { databaseTables, diffSql, typeTables, type Table } from "./dbdiff.fsh";
import { runDbMigrate } from "./dbmigrate.fsh";
import {
  dialectOf,
  PULL_PROGRAM,
  tableTypes,
  type DbColumn,
  type Dialect,
} from "./dbpull.fsh";
import { buildSiteOnce, notSite, watchSite } from "./site.fsh";
import { type Kept } from "./incremental.fsh";
import {
  checkedProgram,
  checkedSource,
  checkedSourceAsync,
  Queries,
  type Prepared,
} from "./queries.fsh";
import { portableErrors } from "./portable.fsh";
import { astDump, typesDump } from "./dumps.fsh";
import { fileAt } from "./program.fsh";
import {
  changesJson,
  changesText,
  ownershipChanges,
  ownershipOf,
  type Owned,
} from "./ownerdiff.fsh";
import {
  formatReviewJson,
  formatReviewMarkdown,
  formatReviewText,
  parseReviewRange,
  reviewCommits,
} from "./review.fsh";
import { programMade, STD_BASE } from "./std.fsh";
import {
  serveDaemon,
  viaDaemon,
  type DaemonRequest,
  type Served,
} from "./daemon.fsh";
import {
  formatWorkerResponse,
  parseWorkerBuildFlags,
  parseWorkerRequest,
  StdinLineReader,
  type WorkerRequest,
  type WorkerResponse,
} from "./worker.fsh";
import { fnReachEnabled, fnReachReset, fnReachTake } from "./fnreach.fsh";
import { startTrace, traceJson, traceTree } from "./comptrace.fsh";
import {
  checkPath,
  compilerDigest,
  keptUnit,
  outputKey,
  readCheck,
  readOutput,
  readWarnings,
  writeOutput,
  type Output,
} from "./checkcache.fsh";
import { sbomOf } from "./sbom.fsh";
import {
  formatLicensesJson,
  formatLicensesText,
  licensesReport,
} from "./licenses.fsh";
import { loadSigningKey, signBinaryFile } from "./sign.fsh";
import {
  buildProvenanceStatement,
  formatProvenanceReport,
  loadVerifyKey,
  packageProvenanceStatement,
  signStatement,
  verifyProvenanceFile,
  writeProvenance,
} from "./provenance.fsh";
import {
  compiledOf,
  definesIn,
  pointerSymbol,
  symbolIn,
  symbolNames,
  type Emitted,
  type Options,
  type StreamConfig,
  itemName,
} from "./emit.fsh";

export type Panic = "unwind" | "abort";

// Whether this run has pointed at `fishc explain` yet.
const HINTED = new Atomic(false);
// Whether errors and warnings print as GitHub Actions annotations, as `--error-format github` asks.
const GITHUB = new Atomic(false);
// Whether a build shows the errors that follow from others, as `--all-errors` asks.
const ALL_ERRORS = new Atomic(false);
// Whether each error is followed by its code's explanation, as `fishc build --explain` asks.
const EXPLAIN = new Atomic(false);

// `formatError` for stderr, painted on a terminal unless NO_COLOR is set, or whenever FORCE_COLOR is.
// The first error a run shows ends with a line naming `fishc explain` for its code, apart from the
// message so nothing matching messages sees it.
function painted(
  e: Ref<CompileError>,
  path: string,
  program: string,
  kind = "error",
  showFixHint = true,
): string {
  if (GITHUB.load()) return githubAnnotations(e, path, program, kind);
  const fix = kind === "error" && showFixHint ? fixHint(e) : "";
  if (kind === "error" && EXPLAIN.load())
    return `${formatError(e, path, program, kind, colourOn(), ALL_ERRORS.load(), explanationsOf(e))}${liftHints(e)}${fix}`;
  const shown = formatError(
    e,
    path,
    program,
    kind,
    colourOn(),
    ALL_ERRORS.load(),
  );
  if (kind !== "error") return shown;
  return HINTED.exchange(true)
    ? `${shown}${liftHints(e)}${fix}`
    : `${shown}${liftHints(e)}${explainHint(e)}${fix}`;
}

// A help line per form an error refuses as not supported yet: the feature that lifts it and what
// to write until then, apart from the message so nothing matching messages sees it.
function liftHints(e: Ref<CompileError>): string {
  let seen = new Set<string>();
  let out = "";
  for (const x of e.errors) {
    if (x.code !== "E0801" || seen.has(x.key)) continue;
    seen.add(x.key);
    const help = liftHelp(x.key);
    if (help !== undefined) out += `\n\n${help}`;
  }
  if (e.errors.length > 0 || e.code !== "E0801") return out;
  const help = liftHelp(e.key);
  return help === undefined ? "" : `\n\n${help}`;
}

// What `fishc explain` says of each code among `e`'s errors, by code.
function explanationsOf(e: Ref<CompileError>): Map<string, string> {
  let out = new Map<string, string>();
  const codes = e.errors.length > 0 ? e.errors.map((x) => x.code) : [e.code];
  for (const code of codes) {
    const text = explain(code);
    if (text !== undefined) out.set(code, text);
  }
  return out;
}

// The line naming `fishc explain` for an error's first code, or "" for a code it doesn't know.
function explainHint(e: Ref<CompileError>): string {
  const code = e.errors.length > 0 ? e.errors[0]!.code : e.code;
  return explain(code) === undefined
    ? ""
    : `\n\nhelp: run 'fishc explain ${code}' to learn more about ${code}`;
}

function colourOn(): boolean {
  const forced = process.env.FORCE_COLOR;
  return forced !== undefined && forced !== "0"
    ? true
    : process.stderr.isTTY === true && (process.env.NO_COLOR ?? "") === "";
}

// A build or check `fishc daemon` was handed, from what its last one kept, its errors and warnings
// written for the client's stderr. A check is the build without linking, so the two share one kept
// state and neither leaves the other's codegen reuse stale.
function daemonBuild(r: Ref<DaemonRequest>, kept: Kept | undefined): Served {
  let looked: string[] = [];
  let shown = "";
  try {
    process.chdir(r.cwd);
    const manifest = findManifest(dirname(resolve(r.file)));
    const panic: Panic = r.panic === "abort" ? "abort" : "unwind";
    let warnings: CompileError[];
    let npmWarnings: string[] = [];
    let next: Kept;
    if (r.command === "check") {
      let made = compiledKept(
        sessionWith(r.locked, false),
        r.file,
        false,
        panic,
        false,
        false,
        looked,
        kept,
        manifest,
      );
      warnings = made.warnings;
      next = made.kept;
    } else {
      let ds = sessionWith(r.locked, false);
      ds.reachableOnly = true;
      let made = builtKept(
        ds,
        r.file,
        r.out,
        r.release,
        panic,
        [...r.links],
        hostTarget(),
        r.leaks,
        r.debug,
        looked,
        kept,
        manifest,
      );
      warnings = made.warnings;
      npmWarnings = npmAdvisoryWarnings(
        npmPartsIn(linesWith(made.ir, NPM_MARK)),
      );
      next = made.kept;
    }
    for (const w of warnings)
      shown +=
        formatError(w, r.file, textOf(r.file), "warning", r.colour) + "\n";
    for (const w of npmWarnings) shown += `${w}\n`;
    return { reply: { code: 0, stderr: shown, stale: false }, kept: next };
  } catch (e) {
    if (e instanceof CompileError)
      shown +=
        formatError(e, r.file, textOf(r.file), "error", r.colour) +
        liftHints(e) +
        explainHint(e) +
        fixHint(e) +
        "\n";
    else shown += `${(e as { message: string }).message}\n`;
    return { reply: { code: 1, stderr: shown, stale: false }, kept: undefined };
  }
}

// Persistent caches held across sequential requests in a `fishc worker` / `fishc build --batch`
// process. Parsed std sections and runtime object digests are reused, while every per-program
// compilation table and global diagnostic flag is reset before each request.
export type WorkerCache = {
  std: {
    kept: Stmt[][];
    times: usize[];
    parses: usize;
    last: usize;
    eager?: boolean;
  };
  stdImage?: StdCheckImage;
  stdImageChecked?: boolean;
  clang?: string;
  clangCc?: string;
  digests: Map<string, string>;
  mathUnits?: Unit[];
};

export function newWorkerCache(): WorkerCache {
  return {
    std: { kept: [], times: [], parses: 0, last: 0, eager: true },
    digests: new Map<string, string>(),
  };
}

function copyDigests(src: Ref<Map<string, string>>): Map<string, string> {
  let out = new Map<string, string>();
  for (const [k, v] of src) out.set(k.clone(), v.clone());
  return out;
}

function copyUnits(src: Ref<Unit[] | undefined>): Unit[] | undefined {
  if (src === undefined) return undefined;
  let out: Unit[] = [];
  for (const u of src!) {
    out.push({
      name: u.name.clone(),
      args: u.args.clone(),
      stdin: u.stdin === undefined ? undefined : u.stdin!.clone(),
      kept: u.kept === undefined ? undefined : u.kept!.clone(),
      inputs: u.inputs.clone(),
    });
  }
  return out;
}

function cloneWorkerStd(std: Ref<WorkerCache["std"]>): WorkerCache["std"] {
  return {
    kept: std.kept.clone(),
    times: std.times.clone(),
    parses: std.parses,
    last: std.last,
    eager: true,
  };
}

// Serves one batch-worker request using `cache` for shared std/runtime state while isolating all
// per-program compilation state, flags, working directory, and environment overrides.
export function handleWorkerRequest(
  req: Ref<WorkerRequest>,
  cache: Mut<WorkerCache>,
): WorkerResponse {
  if (req.command === "ping")
    return { id: req.id.clone(), exitCode: 0, stdout: "pong", stderr: "" };
  if (req.command === "quit")
    return { id: req.id.clone(), exitCode: 0, stdout: "", stderr: "" };

  const savedCwd = process.cwd();
  let savedEnv: { key: string; had: boolean; value: string }[] = [];
  const setTempEnv = (key: string, value: string | undefined): void => {
    let seen = false;
    for (const entry of savedEnv) {
      if (entry.key === key) {
        seen = true;
        break;
      }
    }
    if (!seen) {
      const prev = process.env[key];
      savedEnv.push({
        key: key.clone(),
        had: prev !== undefined,
        value: prev ?? "",
      });
    }
    if (value === undefined) delete process.env[key];
    else process.env[key] = value!;
  };

  const withReached = (resp: WorkerResponse): WorkerResponse => {
    if (!fnReachEnabled()) return resp;
    const reached = fnReachTake();
    fnReachReset();
    return { ...resp, reached };
  };

  try {
    // Reset all process-global diagnostic flags before every request so one build never leaks
    // formatting or error-folding state into the next.
    fnReachReset();
    HINTED.store(false);
    GITHUB.store(req.errorFormat === "github");
    ALL_ERRORS.store(req.allErrors === true);
    EXPLAIN.store(req.explain === true);

    if (req.cwd !== undefined && req.cwd! !== "") process.chdir(req.cwd!);
    if (req.env !== undefined) {
      for (const [k, v] of Object.entries(req.env!)) setTempEnv(k, v);
    }
    if (req.colour === false) {
      setTempEnv("NO_COLOR", "1");
      setTempEnv("FORCE_COLOR", undefined);
    } else if (req.colour === true) {
      setTempEnv("FORCE_COLOR", "1");
      setTempEnv("NO_COLOR", undefined);
    }

    if (req.command === "parse") {
      const src = readFileSync(req.file, "utf8");
      parse(src, { last: 0 });
      return withReached({
        id: req.id.clone(),
        exitCode: 0,
        stdout: "",
        stderr: "",
      });
    }

    const parsedFlags = parseWorkerBuildFlags(req.flags ?? []);
    if (!parsedFlags.ok)
      return {
        id: req.id.clone(),
        exitCode: 2,
        stdout: "",
        stderr: `fishc worker: ${parsedFlags.error}\n`,
      };

    let runtimeUnitOverrides: RuntimeUnitOverride[] = [];
    if (req.runtimeUnits !== undefined && req.runtimeUnits!.length > 0) {
      const parsedUnits = parseRuntimeUnitFlags(req.runtimeUnits!, {
        sourceRoot: sourceRoot(),
      });
      if (parsedUnits.ok === false)
        return {
          id: req.id.clone(),
          exitCode: 2,
          stdout: "",
          stderr: `fishc worker: ${parsedUnits.error}\n`,
        };
      runtimeUnitOverrides = parsedUnits.overrides;
    }

    let session = cachedSession();
    session.std = cloneWorkerStd(cache.std);
    const hasStdImageEnvOverride =
      req.env !== undefined && req.env!["FISH_STD_IMAGE"] !== undefined;
    if (!hasStdImageEnvOverride) {
      if (cache.stdImageChecked === true) {
        session.stdImageChecked = true;
        if (cache.stdImage !== undefined)
          session.stdImage = cache.stdImage!.clone();
      } else {
        attachStdImage(session);
        cache.stdImageChecked = true;
        if (session.stdImage !== undefined)
          cache.stdImage = session.stdImage!.clone();
      }
    }
    session.clang = cache.clang;
    session.clangCc = cache.clangCc;
    session.digests = copyDigests(cache.digests);
    session.mathUnits = copyUnits(cache.mathUnits);
    session.locking.locked = req.locked === true;
    session.locking.offline = req.offline === true;
    if (req.noCache === true || runtimeUnitOverrides.length > 0)
      session.checkCache = false;
    if (runtimeUnitOverrides.length > 0)
      session.runtimeUnits = copyRuntimeUnitOverrides(runtimeUnitOverrides);
    if (parsedFlags.flags.length > 0 || req.overflowChecks !== undefined) {
      session.build = {
        triple: "",
        release: false,
        flags: parsedFlags.flags,
        overflowChecks: req.overflowChecks,
      };
    }

    const release = req.release === true;
    const leaks = req.leaks === true;
    const sim = req.sim === true;
    const debug = req.debug === true;
    const deny = req.denyWarnings === true;
    const targetName =
      req.target !== undefined && req.target! !== "" ? req.target : undefined;
    const sysrootName =
      req.sysroot !== undefined && req.sysroot! !== ""
        ? req.sysroot
        : undefined;
    const wasm = targetName !== undefined && isWasm(targetName!);
    const panicking: Panic =
      wasm || req.panic === "abort" ? "abort" : "unwind";

    if (req.command === "check") {
      let made = checkedFile(plain(session), req.file);
      cache.std = {
        kept: made.session.std.kept.splice(0),
        times: made.session.std.times.splice(0),
        parses: made.session.std.parses,
        last: made.session.std.last,
        eager: true,
      };
      let stderr = "";
      const src = readFileSync(req.file, "utf8");
      const kind = deny ? "error" : "warning";
      for (const w of made.warnings)
        stderr += `${painted(w, req.file, src, kind)}\n`;
      if (deny && made.warnings.length > 0) {
        stderr += `fishc check: ${made.warnings.length} warning${made.warnings.length === 1 ? "" : "s"} denied by '--deny-warnings'\n`;
        return withReached({
          id: req.id.clone(),
          exitCode: 1,
          stdout: "",
          stderr,
        });
      }
      return withReached({
        id: req.id.clone(),
        exitCode: 0,
        stdout: "",
        stderr,
      });
    }

    session.reachableOnly = true;

    if (req.emitLlvm === true) {
      let looked: string[] = [];
      const src = readFileSync(req.file, "utf8");
      let made = compiledIn(
        newCompilation(plain(session)),
        src,
        req.file,
        release,
        panicking,
        false,
        leaks,
        debug,
        looked,
        false,
      );
      cache.std = {
        kept: made.checked.tables.session.std.kept.splice(0),
        times: made.checked.tables.session.std.times.splice(0),
        parses: made.checked.tables.session.std.parses,
        last: made.checked.tables.session.std.last,
        eager: true,
      };
      let stderr = "";
      if (deny && made.checked.warnings.length > 0) {
        for (const w of made.checked.warnings)
          stderr += `${painted(w, req.file, src, "error")}\n`;
        stderr += `fishc build: ${made.checked.warnings.length} warning${made.checked.warnings.length === 1 ? "" : "s"} denied by '--deny-warnings'\n`;
        return withReached({
          id: req.id.clone(),
          exitCode: 1,
          stdout: "",
          stderr,
        });
      }
      return withReached({
        id: req.id.clone(),
        exitCode: 0,
        stdout: made.ir.join("\n"),
        stderr,
      });
    }

    const fromEnv = process.env.FISH_SYSROOT ?? "";
    const sysroot =
      sysrootName ??
      (targetName !== undefined && targetName! !== hostTriple() && fromEnv !== ""
        ? fromEnv
        : undefined);
    const resolved = resolveTarget(targetName, sysroot);
    const placed: Target = {
      ...resolved,
      package: dirname(resolve(req.file)),
    };
    linkerFlags(placed);
    const platform = placed;
    if (platform.cc !== undefined) session.cc = platform.cc;
    const out =
      req.out !== undefined && req.out! !== ""
        ? req.out!
        : `${stem(req.file)}${wasm ? ".wasm" : isWindows(platform.triple) ? ".exe" : ""}`;
    let links: string[] = [];
    if (req.links !== undefined) {
      for (const l of req.links!) links.push(l.clone());
    }
    let looked: string[] = [];
    let made = built(
      session,
      req.file,
      out,
      release,
      panicking,
      links,
      copyTarget(platform),
      leaks,
      debug,
      looked,
      false,
      false,
      sim,
    );
    cache.std = {
      kept: made.session.std.kept.splice(0),
      times: made.session.std.times.splice(0),
      parses: made.session.std.parses,
      last: made.session.std.last,
      eager: true,
    };
    cache.clang = made.session.clang;
    cache.clangCc = made.session.clangCc;
    cache.digests = made.session.digests;
    cache.mathUnits = made.session.mathUnits;

    let stderr = "";
    const src = readFileSync(req.file, "utf8");
    const kind = deny ? "error" : "warning";
    for (const w of made.warnings)
      stderr += `${painted(w, req.file, src, kind)}\n`;
    for (const n of advisoryWarnings(req.file)) stderr += `${n}\n`;
    for (const n of npmAdvisoryWarnings(made.npm)) stderr += `${n}\n`;
    if (deny && made.warnings.length > 0) {
      stderr += `fishc build: ${made.warnings.length} warning${made.warnings.length === 1 ? "" : "s"} denied by '--deny-warnings'\n`;
      return withReached({
        id: req.id.clone(),
        exitCode: 1,
        stdout: "",
        stderr,
      });
    }
    return withReached({
      id: req.id.clone(),
      exitCode: 0,
      stdout: "",
      stderr,
    });
  } catch (e) {
    const stderr =
      e instanceof CompileError
        ? `${painted(e, req.file, textOf(req.file))}\n`
        : `${(e as { message: string }).message}\n`;
    return withReached({
      id: req.id.clone(),
      exitCode: 1,
      stdout: "",
      stderr,
    });
  } finally {
    fnReachReset();
    try {
      process.chdir(savedCwd);
    } catch (_e) {}
    HINTED.store(false);
    GITHUB.store(false);
    ALL_ERRORS.store(false);
    EXPLAIN.store(false);
    for (const entry of savedEnv) {
      if (!entry.had) delete process.env[entry.key];
      else process.env[entry.key] = entry.value;
    }
  }
}

// Runs the JSON-lines batch worker loop on stdin/stdout until EOF or a `quit` request.
function runWorker(): void {
  let cache = newWorkerCache();
  let reader = new StdinLineReader();
  while (true) {
    const line = reader.readLine();
    if (line === undefined) break;
    if (line!.trim() === "") continue;
    const parsed = parseWorkerRequest(line!);
    if (!parsed.ok) {
      const resp: WorkerResponse = {
        id: "",
        exitCode: 2,
        stdout: "",
        stderr: `fishc worker: ${parsed.error}\n`,
      };
      process.stdout.write(formatWorkerResponse(resp));
      continue;
    }
    const req = parsed.request!;
    const resp = handleWorkerRequest(req, cache);
    process.stdout.write(formatWorkerResponse(resp));
    if (req.command === "quit") break;
  }
}

// Runs the same JSON-lines batch worker loop connected to a Unix domain socket at `socketPath`.
// Serves one sequential request stream over the socket, blocking no other task.
@allow("blocking")
async function runWorkerSocket(socketPath: string): Promise<void> {
  let cache = newWorkerCache();
  try {
    const conn = await UnixStream.connect(socketPath);
    const encoder = new TextEncoder();
    const decoder = new TextDecoder();
    let pending: u8[] = [];
    let done = false;
    while (!done) {
      const got = await conn.read(65536);
      if (got.length === 0) break;
      for (const b of got) pending.push(b);
      while (true) {
        let nl: i64 = -1;
        for (let i: usize = 0; i < pending.length; i++) {
          if (pending[i]! === 10) {
            nl = i as i64;
            break;
          }
        }
        if (nl < 0) break;
        let end = nl as usize;
        if (end > 0 && pending[end - 1]! === 13) end = end - 1;
        let lineBytes: u8[] = [];
        for (let i: usize = 0; i < end; i++) lineBytes.push(pending[i]!);
        let rest: u8[] = [];
        for (let i: usize = (nl as usize) + 1; i < pending.length; i++)
          rest.push(pending[i]!);
        pending = rest;
        const line = decoder.decode(lineBytes);
        if (line.trim() === "") continue;
        const parsed = parseWorkerRequest(line);
        if (!parsed.ok) {
          const resp: WorkerResponse = {
            id: "",
            exitCode: 2,
            stdout: "",
            stderr: `fishc worker: ${parsed.error}\n`,
          };
          await conn.write(encoder.encode(formatWorkerResponse(resp)));
          continue;
        }
        const req = parsed.request!;
        const resp = handleWorkerRequest(req, cache);
        await conn.write(encoder.encode(formatWorkerResponse(resp)));
        if (req.command === "quit") {
          done = true;
          break;
        }
      }
    }
  } catch (e) {
    console.error(`fishc worker: ${(e as { message: string }).message}`);
    process.exit(1);
  }
}
// A library C can call: an archive to link, or a shared library to load.
export type Library = "static" | "shared";
// What a build is profiled for: stack samples (true), live memory by allocation site ("heap"), the
// async runtime's timeline ("trace"), the bytes each place copies ("copies"), or nothing.
export type Profiling = boolean | "heap" | "trace" | "copies";

function profilingFlag(profile: Profiling): string {
  return profile === "heap"
    ? "--heap-profile"
    : profile === "trace"
      ? "--trace-runtime"
      : profile === "copies"
        ? "--copies"
        : "--profile";
}

export { analyze } from "./analysis.fsh";

// What compiling a program gives: its IR, the checked program, and the Rust crates its calls go to.
// The program as loaded comes back too, which `fishc watch` keeps. The IR is in pieces, whose text
// joined by newlines is the module's, so a large program's is never held as one string as well.
type Compiled = {
  ir: string[];
  checked: Checked;
  loaded: Loaded;
  emitted: Emitted | undefined;
  helpers: Map<string, string>;
  defines: Functions;
  streamed?: StreamResult;
};

// A build session apart: what a compilation takes, and the caches only building objects reads.
type Caches = {
  clang?: string;
  clangCc?: string;
  cc?: string;
  digests: Map<string, string>;
  mathUnits?: Unit[];
  backend?: string;
};

function apart(session: BuildSession): { core: Session; caches: Caches } {
  return {
    core: {
      locking: session.locking,
      engineHook: session.engineHook,
      std: session.std,
      stdImage: session.stdImage,
      stdImageChecked: session.stdImageChecked,
      timings: session.timings,
      failed: session.failed,
      checkCache: session.checkCache,
      comptimeCache: session.comptimeCache,
      comptimeCacheDir: session.comptimeCacheDir,
      comptimeCacheHits: session.comptimeCacheHits,
      comptimeCacheMisses: session.comptimeCacheMisses,
      reachableOnly: session.reachableOnly,
      build: session.build,
      comptimeSteps: session.comptimeSteps,
      comptimeDepth: session.comptimeDepth,
      layoutSeed: session.layoutSeed,
      moveWorkers: session.moveWorkers,
      checkWorkers: session.checkWorkers,
      verifyContracts: session.verifyContracts,
      runtimeUnits: session.runtimeUnits,
      buildScripts: session.buildScripts,
      npmNativeProbe: session.npmNativeProbe,
      nativeNpmRoots: session.nativeNpmRoots,
      sandbox: session.sandbox,
    },
    caches: {
      clang: session.clang,
      clangCc: session.clangCc,
      cc: session.cc,
      digests: session.digests,
      mathUnits: session.mathUnits,
      backend: session.backend,
    },
  };
}

function together(core: Session, caches: Caches): BuildSession {
  return {
    locking: core.locking,
    engineHook: core.engineHook,
    std: core.std,
    stdImage: core.stdImage,
    stdImageChecked: core.stdImageChecked,
    timings: core.timings,
    failed: core.failed,
    checkCache: core.checkCache,
    comptimeCache: core.comptimeCache,
    comptimeCacheDir: core.comptimeCacheDir,
    comptimeCacheHits: core.comptimeCacheHits,
    comptimeCacheMisses: core.comptimeCacheMisses,
    reachableOnly: core.reachableOnly,
    build: core.build,
    comptimeSteps: core.comptimeSteps,
    comptimeDepth: core.comptimeDepth,
    layoutSeed: core.layoutSeed,
    moveWorkers: core.moveWorkers,
    checkWorkers: core.checkWorkers,
    verifyContracts: core.verifyContracts,
    runtimeUnits: core.runtimeUnits,
    buildScripts: core.buildScripts,
    npmNativeProbe: core.npmNativeProbe,
    nativeNpmRoots: core.nativeNpmRoots,
    sandbox: core.sandbox,
    clang: caches.clang,
    clangCc: caches.clangCc,
    cc: caches.cc,
    digests: caches.digests,
    mathUnits: caches.mathUnits,
    backend: caches.backend,
  };
}

// `session` for a build that keeps nothing of its check once its program is emitted.
function plain(session: Session): Session {
  let made = session;
  made.plain = true;
  return made;
}

// Compiles the program whose entry is `file`, with text `src`, and every file it imports.
/** @throws {CompileError | Error | IoError | JsonError} */
export function compile(
  session: Session,
  src: string,
  file: string,
  release = false,
  panic: Panic = "unwind",
  library = false,
  leaks = false,
  debug = false,
  profile: Profiling = false,
): string {
  let looked: string[] = [];
  return compiledIn(
    newCompilation(session),
    src,
    file,
    release,
    panic,
    library,
    leaks,
    debug,
    looked,
    profile,
  ).ir.join("\n");
}

// Checks the program whose entry is `file` as `compile` would, generating nothing; throws its
// first CompileError. Gives the warnings.
/** @throws {CompileError | Error | IoError} */
export function checkProgram(session: Session, file: string): CompileError[] {
  return checkedFile(session, file).warnings;
}

// `checkProgram`, giving the session back with the check's timings.
/** @throws {CompileError | Error | IoError} */
function checkedFile(
  session: Session,
  file: string,
): { warnings: CompileError[]; session: Session } {
  let looked: string[] = [];
  let queries = new Queries(file, undefined, new Map<string, string>());
  let prepared = queries.prepared(session, looked);
  // An unchanged program's check passed before, so its warnings are all a check gives again.
  const found =
    prepared.key === ""
      ? undefined
      : readCheck(checkPath(prepared.key), prepared.key);
  const replayed = found === undefined ? undefined : readWarnings(found!.state);
  if (replayed !== undefined) {
    let warnings = replayed!;
    for (let i: usize = 0; i < warnings.length; i++)
      warnings[i]!.sources = [...prepared.loaded.sources];
    let { compilation } = prepared;
    let back = compilation.session;
    if (back.timings !== undefined)
      back.timings!.notes.set("check", "cache hit");
    return { warnings, session: back };
  }
  const kept = queries.checkedPrepared(prepared);
  let { checked } = kept;
  return { warnings: checked.warnings, session: checked.tables.session };
}

// CLI check pipeline; async only to fan out parallel move-check workers.
@allow("blocking")
/** @throws {CompileError | Error | IoError} */
async function checkedFileAsync(
  session: Session,
  file: string,
  emitEffects = false,
  asJson = false,
): Promise<{
  warnings: CompileError[];
  session: Session;
  effectsReport?: string;
}> {
  let looked: string[] = [];
  let queries = new Queries(file, undefined, new Map<string, string>());
  let prepared = queries.prepared(session, looked);
  const found =
    emitEffects || prepared.key === ""
      ? undefined
      : readCheck(checkPath(prepared.key), prepared.key);
  const replayed = found === undefined ? undefined : readWarnings(found!.state);
  if (replayed !== undefined) {
    let warnings = replayed!;
    for (let i: usize = 0; i < warnings.length; i++)
      warnings[i]!.sources = [...prepared.loaded.sources];
    let { compilation } = prepared;
    let back = compilation.session;
    if (back.timings !== undefined)
      back.timings!.notes.set("check", "cache hit");
    return { warnings, session: back };
  }
  const kept = await queries.checkedPreparedAsync(prepared);
  let { checked } = kept;
  const effectsReport = emitEffects
    ? formatEffectsReport(
        checked.tables,
        checked.instances,
        checked.effects !== undefined
          ? checked.effects!
          : inferEffects(checked.tables, checked.instances),
        asJson,
      )
    : undefined;
  return {
    warnings: checked.warnings,
    session: checked.tables.session,
    effectsReport,
  };
}

// `fishc check --portable`: prints each form in the program's own files that Bun can't run, and
// whether there were none.
/** @throws {CompileError | IoError} */
function portableReported(entry: string): boolean {
  let clean = true;
  for (const f of portableErrors(entry)) {
    for (const e of f.errors)
      console.error(painted(e, relative(process.cwd(), f.file), f.src));
    if (f.errors.length > 0) clean = false;
  }
  return clean;
}

// The baseline `fishc check --files --update` writes in a package's directory: each file that
// failed to check, by its path from there, with its first error's message.
export const FILES_BASELINE = "check-files.json";
type FilesBaseline = { failing: { file: string; error: string }[] };

// `fishc check --files`: checks each `.fsh` file under `dir` as an entry of its own, needing no
// `main`, and prints whether it checks or its first error. A file failing that the baseline doesn't
// list as failing has regressed, and fails the command; `update` writes the baseline instead.
/** @throws {IoError} */
function checkedFiles(
  fresh: () => BuildSession,
  dir: string,
  update: boolean,
): i64 {
  let problems: string[] = [];
  const files = fishFiles(dir, problems);
  for (const p of problems) console.error(p);
  const manifest = findManifest(dir);
  let names: string[] = [];
  let failing: { file: string; error: string }[] = [];
  for (const path of files) {
    const name = relative(dir, path).split(sep).join("/");
    names.push(name);
    try {
      let looked: string[] = [];
      new Queries(path, manifest, new Map<string, string>(), true).checked(
        plain(fresh()),
        looked,
        undefined,
      );
      console.log(`ok    ${name}`);
    } catch (e) {
      // A checker failing on a file counts as the file failing, so one can't stop the report.
      const error =
        e instanceof CompileError
          ? e.message
          : `internal error: ${(e as { message: string }).message}`;
      const shown =
        e instanceof CompileError
          ? formatError(
              e,
              relative(process.cwd(), path),
              readFileSync(path, "utf8"),
            ).split("\n")[0]!
          : error;
      console.log(`fail  ${name}  ${shown}`);
      failing.push({ file: name, error });
    }
  }
  console.log(
    `\n${files.length - failing.length} of ${files.length} files check`,
  );
  const at = join(dir, FILES_BASELINE);
  if (update) {
    const kept: FilesBaseline = { failing };
    writeFileSync(at, `${indented(JSON.stringify(kept))}\n`);
    console.log(`wrote ${relative(process.cwd(), at)}`);
    return 0;
  }
  let before = new Set<string>();
  if (existsSync(at)) {
    try {
      const kept = JSON.parse<FilesBaseline>(readFileSync(at, "utf8"));
      for (const f of kept.failing) before.add(f.file);
    } catch (e) {
      console.error(
        `fishc check --files: '${relative(process.cwd(), at)}' isn't a baseline this command wrote (${(e as { message: string }).message}); write it again with --update`,
      );
      return 1;
    }
  }
  const now = new Set<string>(failing.map((f) => f.file));
  const fixed = names.filter((n) => before.has(n) && !now.has(n));
  if (fixed.length > 0)
    console.log(
      `${fixed.length} file(s) the baseline lists as failing now check: ${fixed.join(", ")}; record them with 'fishc check --files --update'`,
    );
  const regressed = failing
    .filter((f) => !before.has(f.file))
    .map((f) => f.file);
  if (regressed.length === 0) return 0;
  console.error(
    `fishc check --files: ${regressed.length} file(s) failed that the baseline doesn't list as failing: ${regressed.join(", ")}; fix them, or record them with 'fishc check --files --update'`,
  );
  return 1;
}

// Async counterpart of `compiledIn` that runs parallel body and move checking across worker threads.
@allow("blocking")
/** @throws {CompileError | Error | IoError | JsonError} */
async function compiledInAsync(
  compilation: Compilation,
  src: string,
  file: string,
  release: boolean,
  panic: Panic,
  library: boolean,
  leaks: boolean,
  debug: boolean,
  looked: Mut<string[]>,
  profile: Profiling = false,
  keep: boolean = false,
  allowRuntimeExports: boolean = false,
  ownership: boolean = false,
  sampleProfile: boolean = false,
  fnReach: boolean = false,
  exportPanicHook?: string,
): Promise<Compiled> {
  let program = compilation;
  program.session.build = buildFor(program.session.build, undefined, release);
  const failed = program.session.failed;
  program.session.failed = undefined;
  let made = await checkedSourceAsync(
    program,
    file,
    src,
    library
      ? allowRuntimeExports
        ? new Set<string>()
        : runtimeNames()
      : false,
    looked,
  );
  const sources = [...made.loaded.sources];
  return generated(made.checked, made.loaded, {
    src,
    file,
    release,
    panic,
    library,
    sources,
    leaks,
    ownership,
    profile,
    debug,
    sampleProfile,
    failed,
    keep,
    fnReach,
    exportPanicHook,
  });
}

// The program checked and turned into IR, timed as the codegen stage, its packages bundled in and,
// in a debug build, its debug info added.
/** @throws {CompileError | Error | IoError | JsonError} */
function compiledIn(
  compilation: Compilation,
  src: string,
  file: string,
  release: boolean,
  panic: Panic,
  library: boolean,
  leaks: boolean,
  debug: boolean,
  looked: Mut<string[]>,
  profile: Profiling = false,
  keep: boolean = false,
  allowRuntimeExports: boolean = false,
  ownership: boolean = false,
  sampleProfile: boolean = false,
  fnReach: boolean = false,
  exportPanicHook?: string,
): Compiled {
  let program = compilation;
  program.session.build = buildFor(program.session.build, undefined, release);
  // What a build's codegen fails on is collected in the session's list, when it has one.
  const failed = program.session.failed;
  program.session.failed = undefined;
  let made = checkedSource(
    program,
    file,
    src,
    library
      ? allowRuntimeExports
        ? new Set<string>()
        : runtimeNames()
      : false,
    looked,
  );
  const sources = [...made.loaded.sources];
  return generated(made.checked, made.loaded, {
    src,
    file,
    release,
    panic,
    library,
    sources,
    leaks,
    ownership,
    profile,
    debug,
    sampleProfile,
    failed,
    keep,
    fnReach,
    exportPanicHook,
  });
}

// `codegenChecked`, its errors given the program's files. A function of its own so that what
// codegen made is returned straight from the call: unwrapped from a local after the `try`, the
// checked program and its IR would be copied whole while the originals stayed alive.
/** @throws {CompileError | Error | IoError | JsonError} */
type PoolSinkState = {
  pools: StreamingClangPool[];
  poolSession: BuildSession;
  unitArgs: string[];
  keeping: boolean;
  emitManifest: boolean;
  cachedUnits: Unit[];
  poolError: string | undefined;
};

class PoolSinkHolder {
  lock: Lock<PoolSinkState>;
  constructor(state: PoolSinkState) {
    this.lock = new Lock<PoolSinkState>(state);
  }
}

// Sink that hands each unit completed during codegen straight to `StreamingClangPool`.
class PoolUnitSink implements UnitSink {
  holder: shared<PoolSinkHolder>;

  constructor(holder: shared<PoolSinkHolder>) {
    this.holder = holder;
  }

  onUnit(this: Mut<this>, emitted: EmittedUnit): void {
    this.holder.lock.update((s): void => {
      if (s.poolError !== undefined || s.pools.length === 0) return;
      try {
        const u: Unit = s.keeping
          ? {
              name: emitted.name,
              args: [...s.unitArgs],
              kept: keptUnit(emitted.text),
              inputs: [],
            }
          : {
              name: emitted.name,
              args: [...s.unitArgs],
              stdin: emitted.text,
              inputs: [],
            };
        s.pools[0]!.submit(s.poolSession, u, true);
        if (!s.keeping && !s.emitManifest) {
          s.cachedUnits.push({
            name: u.name,
            args: u.args,
            kept: u.kept,
            inputs: [],
          });
        } else {
          s.cachedUnits.push(u);
        }
      } catch (e) {
        s.poolError = e.message;
      }
    });
  }
}

/** @throws {CompileError | Error | IoError | JsonError} */
function codegenSourced(
  checked: Checked,
  options: Options,
  names: Names,
  sources: Ref<Source[]>,
): {
  ir: string[];
  checked: Checked;
  emitted: Emitted | undefined;
  helpers: Map<string, string>;
  defines: Functions;
  streamed?: StreamResult;
} {
  try {
    return codegenChecked(checked, options);
  } catch (e) {
    if (e instanceof CompileError) throw sourced(e, names, sources);
    throw e;
  }
}

/** @throws {CompileError | Error | IoError | JsonError} */
function codegenSourcedWithSink(
  checked: Checked,
  options: Options,
  names: Names,
  sources: Ref<Source[]>,
  sink: Mut<Dyn<UnitSink>>,
): {
  ir: string[];
  checked: Checked;
  emitted: Emitted | undefined;
  helpers: Map<string, string>;
  defines: Functions;
  streamed?: StreamResult;
} {
  try {
    return codegenCheckedWithSink(checked, options, sink);
  } catch (e) {
    if (e instanceof CompileError) throw sourced(e, names, sources);
    throw e;
  }
}

// The IR of a checked program, timed as the codegen stage, with its packages bundled in and, in a
// debug build, its debug info added.
/** @throws {CompileError | Error | IoError | JsonError} */
function generated(
  checked: Checked,
  loaded: Loaded,
  options: Options,
): Compiled {
  const names = copyNames(checked.tables.names);
  const { src, file, release } = options;
  const debug = options.debug === true;
  const sampleProfile = options.sampleProfile === true;
  const coverage = options.coverage === true;
  const started = stageStart(checked.tables.session);
  let done = codegenSourced(checked, options, names, loaded.sources);
  if (done.streamed !== undefined) {
    stageEnd(done.checked.tables.session, "codegen", started);
    stopAfter(done.checked.tables.session, "codegen");
    return {
      ir: done.ir,
      checked: done.checked,
      loaded,
      emitted: done.emitted,
      helpers: done.helpers,
      defines: done.defines,
      streamed: done.streamed,
    };
  }
  const bundling = partStart(done.checked.tables.session);
  let ir = bundled(done.ir, done.defines.marks, loaded);
  if (coverage)
    ir = [
      withCoverage(
        ir.join("\n"),
        src,
        file,
        loaded.sources,
        process.platform === "darwin",
      ),
    ];
  else if (debug || sampleProfile)
    ir = [
      withDebugInfo(
        ir.join("\n"),
        src,
        file,
        [...loaded.sources],
        release,
        !debug && sampleProfile,
        sampleProfile,
      ),
    ];
  partEnd(done.checked.tables.session, "codegen bundle", bundling);
  stageEnd(done.checked.tables.session, "codegen", started);
  stopAfter(done.checked.tables.session, "codegen");
  // Debug info and coverage rewrite every function, so what codegen made of each is stale.
  return {
    ir,
    checked: done.checked,
    loaded,
    emitted: done.emitted,
    helpers: done.helpers,
    defines: coverage || debug || sampleProfile ? new Functions(0) : done.defines,
  };
}

// Builds `file` as a JavaScript module at `out`, `<name>.js` when it isn't given, with the `.d.ts`
// typing its exports beside it. A library has no `main`. Gives the
// warnings.
/** @throws {CompileError | Error | IoError} */
function buildJs(
  session: Session,
  file: string,
  out: string | undefined,
  release: boolean,
  library: boolean,
): CompileError[] {
  let compilation = newCompilation(plain(session));
  compilation.session.build = buildFor(
    compilation.session.build,
    "js",
    release,
  );
  let looked: string[] = [];
  const src = readFileSync(file, "utf8");
  const none = new Set<string>();
  let made = checkedSource(
    compilation,
    file,
    src,
    library ? none : false,
    looked,
  );
  const sources = [...made.loaded.sources];
  const names = copyNames(made.checked.tables.names);
  let warnings = [...made.checked.warnings];
  let module: JsModule;
  const jsRelease = !(
    made.checked.tables.session.build?.overflowChecks ?? !release
  );
  try {
    module = jsModule(made.checked, {
      src,
      file,
      sources: [...sources],
      release: jsRelease,
      library,
    });
  } catch (e) {
    throw sourced(e, names, sources);
  }
  for (const w of module.warnings) warnings.push(w.clone());
  const named = out ?? `${stem(file)}.js`;
  writeFileSync(named, module.js);
  writeFileSync(`${named.replace(/\.m?js$/, "")}.d.ts`, module.dts);
  return warnings;
}

// The IR with the program's packages bundled into it, those its code reaches, when it reaches any.
// `marks` is the lines kept of the functions the IR holds only the first line of.
/** @throws {CompileError | Error | IoError | JsonError} */
function bundled(
  ir: string[],
  marks: Ref<string[]>,
  loaded: Ref<Loaded>,
): string[] {
  let seen = new Set<usize>();
  const exporting = "@fsh_rt_js_export(ptr @fsh.js.bundle";
  for (const line of [
    ...linesWith(ir, exporting),
    ...linesWith(marks, exporting),
  ]) {
    const m =
      /^\s+(?:%\S+ = )?(?:call|invoke) ptr @fsh_rt_js_export\(ptr @fsh\.js\.bundle, i64 (\d+)/.exec(
        line,
      );
    if (m !== null) seen.add((Number(m[1]!) ?? 0) as usize);
  }
  let used = [...seen];
  used.sort((a, b) => (a as i64) - (b as i64));
  if (used.length === 0) return ir;
  const made = bundleKept(loaded.packages, used);
  const bytes = new TextEncoder().encode(made.json);
  // Escaped into bytes and decoded once: a string grown a character at a time is copied each time.
  let escaped: u8[] = [];
  const hex = "0123456789ABCDEF";
  for (const c of bytes) {
    if (c >= 0x20 && c < 0x7f && c !== 0x22 && c !== 0x5c) escaped.push(c);
    else {
      escaped.push(0x5c);
      escaped.push(hex.charCodeAt((c >> 4) as usize) as u8);
      escaped.push(hex.charCodeAt((c & 15) as usize) as u8);
    }
  }
  const text = new TextDecoder().decode(escaped);
  let out = ir;
  out.push(
    `@fsh.js.bundle = private unnamed_addr constant [${bytes.length + 1} x i8] c"${text}\\00"`,
  );
  for (const p of made.npm) out.push(`${NPM_MARK}${JSON.stringify(p)}`);
  out.push("");
  return out;
}

// The C names a library's exports can't take besides C's keywords, since an export would replace
// them: the runtime's own calls, read from its code without its comments and strings, then the
// math and unwinding functions the IR, or LLVM lowering it, calls, which no text names, then the
// runtime's `Math` functions and the C ones they call.
const LOWERED = [
  "fma",
  "feclearexcept",
  "feraiseexcept",
  "pow",
  "powf",
  "fmod",
  "fmodf",
  "sqrt",
  "sqrtf",
  "floor",
  "floorf",
  "ceil",
  "ceilf",
  "trunc",
  "truncf",
  "round",
  "roundf",
  "fabs",
  "fabsf",
  "exp",
  "expf",
  "log",
  "logf",
  "sin",
  "sinf",
  "cos",
  "cosf",
  "memset",
  "memmove",
  "memcpy",
  "memcmp",
  "bzero",
  "abort",
  "exit",
  "fflush",
  "dprintf",
  "printf",
  "malloc",
  "calloc",
  "realloc",
  "free",
  "write",
  "qsort",
];
export function runtimeNames(): Set<string> {
  let names = new Set<string>();
  const code = NATIVE.replace(
    /\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'/g,
    " ",
  );
  for (const m of code.matchAll(/\b([a-z_][a-z0-9_]*)\s*\(/g))
    if (!C_KEYWORDS.has(m[1]!)) names.add(m[1]!);
  for (const line of RUNTIME) {
    const m = /^declare [^@]*@([\w.]+)\(/.exec(line);
    if (m !== null) names.add(m[1]!);
  }
  for (const f of LOWERED) names.add(f);
  for (const f of MATH_RUNTIME) names.add(`fsh_math_${f}`);
  return names;
}

// Builds `file` into a library at `out`'s directory, `lib<name>.a` or a shared one, with
// `<name>.h` declaring its exports beside it. Gives the warnings and the files the build read.
/** @throws {CompileError | Error | IoError | JsonError} */
// `glue` is C compiled into the library, a Node addon's, a Python module's or a mobile module's,
// with `glueFlags` such as its include paths, whose caller writes any header itself. A shared library with glue is built at `out` itself, finding what the glue
// leaves undefined, such as N-API's functions, in the process that loads it.
export function buildLibrary(
  session: BuildSession,
  file: string,
  out: string,
  kind: Library,
  release = false,
  panic: Panic = "unwind",
  links: string[] = [],
  target: Target = hostTarget(),
  debug = false,
  glue?: string,
  glueFlags: string[] = [],
  glueShim?: string,
  exportPanicHook?: string,
  bundleLoader?: string,
): { warnings: CompileError[]; looked: string[] } {
  const src = readFileSync(file, "utf8");
  let { core, caches } = apart(session);
  const libRuntimeUnits =
    core.runtimeUnits === undefined
      ? undefined
      : copyRuntimeUnitOverrides(core.runtimeUnits!);
  core.build = buildFor(core.build, target.triple, release);
  let looked: string[] = [];
  const made = compiledIn(
    newCompilation(core),
    src,
    file,
    release,
    panic,
    true,
    false,
    debug,
    looked,
    false,
    false,
    false,
    false,
    false,
    false,
    exportPanicHook,
  );
  const pieces: Ref<string[]> = made.ir;
  const ir = pieces.join("\n");
  const checked: Ref<Checked> = made.checked;
  const shim = rustShim(made.loaded.rust, checked);
  if (shim !== undefined) refuseForeignRust(target);
  const wanted = packageLinks(made.loaded.fish, links);
  if (!existsSync(dirname(out)))
    throw new Error(
      `can't write the library: the directory '${dirname(out)}' doesn't exist`,
    );
  const name = basename(out)
    .replace(/^lib/, "")
    .replace(/\.(a|so|dylib)$/, "");
  const dir = scratchDir("fishc-");
  const fish = join(dir, "fish.o");
  const optimize =
    target.opt !== undefined ? `-O${target.opt!}` : release ? "-O2" : "-O0";
  const none: string[] = [];
  const g = debug ? ["-g"] : [...none];
  // A library is never timed, so its objects are built within a session holding only the caches.
  let libSession = newSession();
  libSession.runtimeUnits = libRuntimeUnits;
  let building = together(libSession, caches);
  try {
    let objects: string[] = [];
    const rtUnits = runtimeUnits(
      pieces,
      release,
      true,
      copyTarget(target),
      false,
      false,
      building.runtimeUnits === undefined
        ? undefined
        : copyRuntimeUnitOverrides(building.runtimeUnits!),
    );
    for (const o of cachedObjects(building, rtUnits)) objects.push(o);
    for (const o of mathObjects(building, [...target.compile])) objects.push(o);
    let glueObj: string | undefined = undefined;
    if (glue !== undefined && glue!.endsWith(".fsh")) {
      const glueSrc = readFileSync(glue!, "utf8");
      let glueCore = newSession();
      glueCore.build = buildFor(glueCore.build, target.triple, release);
      let glueLooked: string[] = [];
      const glueMade = compiledIn(
        newCompilation(glueCore),
        glueSrc,
        glue!,
        release,
        panic,
        true,
        false,
        debug,
        glueLooked,
      );
      const glueObject = join(dir, "glue.o");
      run(
        [
          target.cc ?? "clang",
          ...target.compile,
          "-c",
          "-fPIC",
          "-x",
          "ir",
          "-",
          "-o",
          glueObject,
          optimize,
          ...g,
        ],
        glueMade.ir.join("\n"),
      );
      glueObj = glueObject;
      objects.push(glueObject);
    }
    if (kind === "shared") {
      const darwin =
        target.triple === ""
          ? process.platform === "darwin"
          : target.triple.includes("-apple-");
      const extension = darwin ? "dylib" : "so";
      const cGluePath =
        glue !== undefined && !glue!.endsWith(".fsh") ? glue! : glueShim;
      const useBundle = darwin && bundleLoader !== undefined;
      const glued =
        glue === undefined
          ? [...none]
          : [
              ...(cGluePath !== undefined
                ? [...glueFlags, "-x", "c", cGluePath!, "-x", "none"]
                : none),
              ...(darwin && !useBundle
                ? ["-undefined", "dynamic_lookup"]
                : none),
            ];
      const sharedKind = useBundle
        ? ["-bundle", "-bundle_loader", bundleLoader!]
        : ["-shared"];
      const written =
        glue === undefined
          ? join(dirname(out), `lib${name}.${extension}`)
          : out;
      const chosen = linkerFlags(target);
      run(
        [
          target.cc ?? "clang",
          ...target.compile,
          ...target.link,
          ...chosen,
          ...reproducibleFlags(target, chosen),
          ...sharedKind,
          "-fPIC",
          "-pthread",
          "-x",
          "ir",
          "-",
          "-x",
          "none",
          ...objects,
          ...glued,
          "-funwind-tables",
          "-o",
          written,
          optimize,
          ...g,
          "-lm",
          ...wanted.map((l) => `-l${l}`),
          ...runtimeLinks(pieces, target),
          ...(shim !== undefined ? [shim.lib, ...shim.links] : none),
        ],
        ir,
      );
    } else {
      run(
        [
          target.cc ?? "clang",
          ...target.compile,
          "-c",
          "-fPIC",
          "-x",
          "ir",
          "-",
          "-o",
          fish,
          optimize,
          ...g,
        ],
        ir,
      );
      const cGluePath =
        glue !== undefined && !glue!.endsWith(".fsh") ? glue! : glueShim;
      if (cGluePath !== undefined && glueObj === undefined) {
        const glueObject = join(dir, "glue.o");
        run([
          target.cc ?? "clang",
          ...target.compile,
          ...glueFlags,
          "-c",
          "-fPIC",
          "-x",
          "c",
          cGluePath!,
          "-o",
          glueObject,
          optimize,
          ...g,
        ]);
        objects.push(glueObject);
      } else if (cGluePath !== undefined) {
        const shimObject = join(dir, "shim.o");
        run([
          target.cc ?? "clang",
          ...target.compile,
          ...glueFlags,
          "-c",
          "-fPIC",
          "-x",
          "c",
          cGluePath!,
          "-o",
          shimObject,
          optimize,
          ...g,
        ]);
        objects.push(shimObject);
      }
      const archive =
        shim !== undefined
          ? join(dir, "fish.a")
          : join(dirname(out), `lib${name}.a`);
      if (target.ar !== "ar" && which(target.ar) === null)
        throw new Error(
          `fishc build: a static library for ${target.triple} is archived with llvm-ar, which isn't on PATH; install LLVM and put its bin directory on PATH, or build with --lib=shared`,
        );
      // Apple's ar and libtool stamp members with their files' times unless ZERO_AR_DATE is set;
      // GNU ar and llvm-ar leave them out with `D`, which Apple's ar refuses.
      const apple = process.platform === "darwin" && target.ar === "ar";
      run(
        apple
          ? ["env", "ZERO_AR_DATE=1", "ar", "rcs", archive, fish, ...objects]
          : [target.ar, "rcsD", archive, fish, ...objects],
      );
      // The shim's archive is merged in, so the library is still one file to link.
      if (shim !== undefined && process.platform === "darwin")
        run([
          "env",
          "ZERO_AR_DATE=1",
          "libtool",
          "-static",
          "-o",
          join(dirname(out), `lib${name}.a`),
          archive,
          shim.lib,
        ]);
      else if (shim !== undefined)
        run(
          ["ar", "-M"],
          `CREATE ${join(dirname(out), `lib${name}.a`)}\nADDLIB ${archive}\nADDLIB ${shim.lib}\nSAVE\nEND\n`,
        );
    }
    let exported: Ref<Instance>[] = [];
    for (const i of compiledOf(checked))
      if (bodyOf(checked.tables.arenas, i).exported === true) exported.push(i);
    if (glue === undefined) {
      writeFileSync(
        join(dirname(out), `${name}.h`),
        header(name, checked.tables, exported),
      );
      const darwin =
        target.triple === ""
          ? process.platform === "darwin"
          : target.triple.includes("-apple-");
      const file =
        kind === "static"
          ? `lib${name}.a`
          : `lib${name}.${darwin ? "dylib" : "so"}`;
      const libs = [
        "-lm",
        ...threading(target),
        ...wanted.map((l) => `-l${l}`),
        ...runtimeLinks(pieces, target),
        ...(shim !== undefined ? shim.links : none),
      ];
      writeFileSync(
        join(dirname(out), `${name}.pc`),
        pkgConfig(name, packageVersion(file), kind, libs),
      );
      writeFileSync(
        join(dirname(out), `${name}Config.cmake`),
        cmakeConfig(name, kind, file, libs),
      );
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  return { warnings: made.checked.warnings, looked };
}

// Builds `file` into a versioned stable-ABI prebuilt Fish package at `out`'s directory:
// a runtime-free `lib<name>.a` (or shared `.dylib`/`.so`), `<name>.fshabi.json` interface
// manifest with SHA-256 checksums, and `<name>.abi.fsh` consumer bindings.
/** @throws {CompileError | Error | IoError | JsonError} */
export function buildPrebuiltPackage(
  session: BuildSession,
  file: string,
  out: string,
  kind: AbiLinkKind = "static",
  release = false,
  panic: Panic = "unwind",
  links: string[] = [],
  target: Target = hostTarget(),
  debug = false,
  pkgName?: string,
  pkgVersion?: string,
): {
  manifest: AbiManifest;
  manifestPath: string;
  libraryPath: string;
  bindingPath: string;
  warnings: CompileError[];
} {
  const absFile = resolve(file);
  const src = readFileSync(absFile, "utf8");
  const outDir = dirname(out);
  if (!existsSync(outDir))
    throw new Error(
      `can't write the prebuilt package: the directory '${outDir}' doesn't exist`,
    );
  const name =
    pkgName !== undefined && pkgName !== ""
      ? pkgName!
      : basename(out)
          .replace(/^lib/, "")
          .replace(/\.(a|so|dylib)$/, "");
  const version =
    pkgVersion !== undefined && pkgVersion !== ""
      ? pkgVersion!
      : packageVersion(absFile);
  const triple = resolvedAbiTriple(target);
  const darwin =
    target.triple === ""
      ? process.platform === "darwin"
      : target.triple.includes("-apple-");
  const libraryFile =
    kind === "static"
      ? `lib${name}.a`
      : `lib${name}.${darwin ? "dylib" : "so"}`;
  const libraryPath = join(outDir, libraryFile);
  const manifestPath = join(outDir, `${name}${ABI_MANIFEST_EXT}`);
  const bindingPath = join(outDir, `${name}.abi.fsh`);

  const surface = extractAbiSurface(src, name, triple);
  const prelim = createAbiManifest(
    name,
    version,
    triple,
    kind,
    libraryFile,
    "",
    surface,
  );

  let { core } = apart(session);
  core.build = buildFor(core.build, target.triple, release);
  const dir = scratchDir("fishc-abi-");
  const optimize =
    target.opt !== undefined ? `-O${target.opt!}` : release ? "-O2" : "-O0";
  const none: string[] = [];
  const g = debug ? ["-g"] : [...none];
  try {
    const shimPath = join(dir, "__abi_shim.fsh");
    const shimSrc = generateLibraryShim(absFile, dir, prelim, surface.origins);
    writeFileSync(shimPath, shimSrc);
    let looked: string[] = [];
    const made = compiledIn(
      newCompilation(core),
      shimSrc,
      shimPath,
      release,
      panic,
      true,
      false,
      debug,
      looked,
    );
    const ir = made.ir.join("\n");
    const fishObj = join(dir, "fish.o");
    run(
      [
        target.cc ?? "clang",
        ...target.compile,
        "-c",
        "-fPIC",
        "-x",
        "ir",
        "-",
        "-o",
        fishObj,
        optimize,
        ...g,
      ],
      ir,
    );

    if (kind === "shared") {
      if (target.linker === "fish")
        throw new Error(
          "fishc build: '--lib=prebuilt-shared' cannot be combined with '--linker fish'; omit '--linker fish' to link a shared prebuilt library",
        );
      const chosen = linkerFlags(target);
      const wanted = packageLinks(made.loaded.fish, links);
      run([
        target.cc ?? "clang",
        ...target.compile,
        ...target.link,
        ...chosen,
        ...reproducibleFlags(target, chosen),
        "-shared",
        "-fPIC",
        ...(darwin ? ["-undefined", "dynamic_lookup"] : none),
        fishObj,
        "-o",
        libraryPath,
        optimize,
        ...g,
        "-lm",
        ...wanted.map((l) => `-l${l}`),
      ]);
    } else {
      if (target.ar !== "ar" && which(target.ar) === null)
        throw new Error(
          `fishc build: a static library for ${target.triple} is archived with llvm-ar, which isn't on PATH; install LLVM and put its bin directory on PATH, or build with --lib=prebuilt-shared`,
        );
      const apple = process.platform === "darwin" && target.ar === "ar";
      // Prebuilt Fish archives contain only package objects so host and packages share one runtime.
      run(
        apple
          ? ["env", "ZERO_AR_DATE=1", "ar", "rcs", libraryPath, fishObj]
          : [target.ar, "rcsD", libraryPath, fishObj],
      );
    }

    const digest = sha256File(libraryPath);
    const manifest = createAbiManifest(
      name,
      version,
      triple,
      kind,
      libraryFile,
      digest,
      surface,
    );
    writeFileSync(manifestPath, serializeAbiManifest(manifest));
    writeFileSync(bindingPath, generateConsumerBinding(manifest));
    return {
      manifest,
      manifestPath,
      libraryPath,
      bindingPath,
      warnings: made.checked.warnings,
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// Validates a prebuilt package manifest and compiled object for `target`, and writes its
// consumer Fish binding module. Throws on any ABI version, target, signature, or checksum mismatch.
/** @throws {Error | IoError} */
export function consumePrebuiltPackage(
  manifestPath: string,
  target: Target = hostTarget(),
  bindingOutPath?: string,
): { manifest: AbiManifest; libraryPath: string; bindingPath: string } {
  const checked = validateAbiPackage(manifestPath, resolvedAbiTriple(target));
  if (checked.ok === false) {
    throw new Error(`${checked.code}: ${checked.message}`);
  }
  if (!isSafePackageName(checked.manifest.packageName)) {
    throw new Error(
      `E_ABI_MANIFEST_INVALID: unsafe packageName '${checked.manifest.packageName}'`,
    );
  }
  const outPath =
    bindingOutPath !== undefined
      ? bindingOutPath!
      : join(dirname(manifestPath), `${checked.manifest.packageName}.abi.fsh`);
  writeFileSync(outPath, generateConsumerBinding(checked.manifest));
  return {
    manifest: checked.manifest,
    libraryPath: checked.libraryPath,
    bindingPath: outPath,
  };
}

export type WorkspaceBuildMember = {
  name: string;
  kind: "lib" | "app";
  dir: string;
  entryFile: string;
  sourceFiles: string[];
  dependsOn: string[];
};

export type WorkspaceBuildResult = {
  plan: RebuildPlan;
  rebuilt: string[];
  skipped: string[];
  artifacts: Map<string, string>;
  cachePath: string;
};

function hasTransitiveRebuiltLib(
  pkgName: string,
  byName: Ref<Map<string, usize>>,
  members: Ref<WorkspaceBuildMember[]>,
  rebuiltLibs: Ref<Set<string>>,
): boolean {
  let visited = new Set<string>();
  let queue: string[] = [pkgName];
  visited.add(pkgName);
  let head: usize = 0;
  while (head < queue.length) {
    const curr = queue[head]!;
    head++;
    const idx = byName.get(curr);
    if (idx === undefined) continue;
    for (const dep of members[idx!]!.dependsOn) {
      if (rebuiltLibs.has(dep)) return true;
      if (!visited.has(dep)) {
        visited.add(dep);
        queue.push(dep);
      }
    }
  }
  return false;
}

// Incrementally builds a multi-package workspace in topological order using interface-hash
// invalidation and stable-ABI prebuilt libraries. Body-only edits rebuild only the edited
// package and skip unaffected downstream libraries; static executables relink when a
// transitive library dependency was rebuilt.
/** @throws {CompileError | Error | IoError | JsonError} */
export function buildWorkspacePackages(
  makeSession: () => BuildSession,
  rootDir: string,
  members: Ref<WorkspaceBuildMember[]>,
  outDir: string,
  linkKind: AbiLinkKind = "shared",
  target: Target = hostTarget(),
): WorkspaceBuildResult {
  for (const m of members) {
    if (!isSafePackageName(m.name)) {
      throw new Error(
        `workspace build: unsafe package name '${m.name}'`,
      );
    }
  }
  mkdirSync(outDir, { recursive: true });
  const triple = resolvedAbiTriple(target);
  const cachePath = join(outDir, ".fish-pkg-cache.json");
  let prevMap = new Map<string, PackageFingerprint>();
  let prevEntries = new Map<string, PackageCacheEntry>();
  if (existsSync(cachePath)) {
    const cached = parseWorkspaceCache(readFileSync(cachePath, "utf8"));
    if (
      cached.ok &&
      cached.schemaVersion === 1 &&
      cached.linkKind === linkKind &&
      cached.targetTriple === triple
    ) {
      for (const entry of cached.packages) {
        prevMap.set(entry.name, {
          name: entry.name.clone(),
          sourceHash: entry.sourceHash.clone(),
          interfaceHash: entry.interfaceHash.clone(),
          fileCount: entry.fileCount,
        });
        prevEntries.set(entry.name, entry.clone());
      }
    }
  }

  let nodes: PackageNode[] = [];
  let byName = new Map<string, usize>();
  let currMap = new Map<string, PackageFingerprint>();
  for (let i: usize = 0; i < members.length; i++) {
    const m: Ref<WorkspaceBuildMember> = members[i]!;
    byName.set(m.name, i);
    nodes.push({
      name: m.name.clone(),
      dir: m.dir.clone(),
      files: [...m.sourceFiles],
      dependsOn: [...m.dependsOn],
    });
    const fp = computePackageInterfaceHashFromDir(
      m.name,
      m.dir,
      m.sourceFiles,
    );
    currMap.set(m.name, fp);
  }

  const graph: WorkspacePackageGraph = {
    rootDir: rootDir.clone(),
    packages: nodes,
  };
  const plan = planPackageRebuild(graph, prevMap, currMap);
  if (!plan.ok) {
    throw new Error(
      `workspace package graph is cyclic: ${plan.cycle.join(", ")}`,
    );
  }

  let rebuilt: string[] = [];
  let skipped: string[] = [];
  let rebuiltLibs = new Set<string>();
  let artifacts = new Map<string, string>();
  let nextEntries: PackageCacheEntry[] = [];

  for (const dec of plan.decisions) {
    const idx = byName.get(dec.name);
    if (idx === undefined) continue;
    const m: Ref<WorkspaceBuildMember> = members[idx!]!;
    const currFp = currMap.get(dec.name)!;
    const prevEntry = prevEntries.get(dec.name);

    const hasCachedArtifact =
      prevEntry !== undefined &&
      prevEntry!.libraryPath !== "" &&
      existsSync(prevEntry!.libraryPath) &&
      (m.kind !== "lib" ||
        (prevEntry!.manifestPath !== "" &&
          existsSync(prevEntry!.manifestPath) &&
          existsSync(join(outDir, `${m.name}_abi.fsh`))));

    const needsStaticRelink =
      m.kind === "app" &&
      linkKind === "static" &&
      hasTransitiveRebuiltLib(dec.name, byName, members, rebuiltLibs);

    if (!dec.rebuild && !needsStaticRelink && hasCachedArtifact) {
      skipped.push(dec.name.clone());
      artifacts.set(dec.name, prevEntry!.libraryPath.clone());
      nextEntries.push(prevEntry!.clone());
      continue;
    }

    if (m.kind === "lib") {
      const built = buildPrebuiltPackage(
        makeSession(),
        join(m.dir, m.entryFile),
        join(outDir, m.name),
        linkKind,
        false,
        "unwind",
        [],
        target.clone(),
        false,
        m.name,
        "0.1.0",
      );
      const _consumed = consumePrebuiltPackage(
        built.manifestPath,
        target.clone(),
        join(outDir, `${m.name}_abi.fsh`),
      );
      rebuilt.push(dec.name.clone());
      rebuiltLibs.add(dec.name.clone());
      artifacts.set(dec.name, built.libraryPath.clone());
      nextEntries.push({
        name: dec.name.clone(),
        sourceHash: currFp.sourceHash.clone(),
        interfaceHash: currFp.interfaceHash.clone(),
        fileCount: currFp.fileCount,
        abiFingerprint: built.manifest.interfaceFingerprint.clone(),
        libraryPath: built.libraryPath.clone(),
        manifestPath: built.manifestPath.clone(),
      });
    } else {
      // Collect all compiled library dependencies in reverse topological order.
      let libPaths: string[] = [];
      let revOrder = [...plan.order];
      revOrder.reverse();
      for (const depName of revOrder) {
        if (depName === dec.name) continue;
        const depIdx = byName.get(depName);
        if (depIdx === undefined) continue;
        if (members[depIdx!]!.kind !== "lib") continue;
        const lp = artifacts.get(depName);
        if (lp !== undefined) libPaths.push(lp!);
      }
      const binOut = join(outDir, m.name);
      let linkTarget = copyTarget(target);
      if (linkKind === "shared") {
        linkTarget.link.push("-Xlinker");
        linkTarget.link.push("-rpath");
        linkTarget.link.push("-Xlinker");
        linkTarget.link.push(resolve(outDir));
      }
      build(
        makeSession(),
        join(m.dir, m.entryFile),
        binOut,
        false,
        "unwind",
        [],
        linkTarget,
        true,
        false,
        false,
        false,
        libPaths,
      );
      rebuilt.push(dec.name.clone());
      artifacts.set(dec.name, binOut.clone());
      nextEntries.push({
        name: dec.name.clone(),
        sourceHash: currFp.sourceHash.clone(),
        interfaceHash: currFp.interfaceHash.clone(),
        fileCount: currFp.fileCount,
        abiFingerprint: "",
        libraryPath: binOut.clone(),
        manifestPath: "",
      });
    }
  }

  writeFileSync(cachePath, serializeWorkspaceCache(linkKind, triple, nextEntries));
  return {
    plan,
    rebuilt,
    skipped,
    artifacts,
    cachePath,
  };
}

// `fishc dev`'s builds: with `handlers`, the program as a shared library its host loads, its serve
// answering through the host; else the host, an executable. `glue` is the C half it links. Gives
// the warnings, and the shapes of the state the handlers keep and their routes, as "GET /path";
// `looked` is given the files read.
/** @throws {CompileError | Error | IoError | JsonError} */
export function buildDev(
  session: BuildSession,
  file: string,
  out: string,
  glue: string,
  handlers: boolean,
  looked: Mut<string[]>,
): { warnings: CompileError[]; shapes: string; routes: string[] } {
  const src = readFileSync(file, "utf8");
  let { core, caches } = apart(session);
  core.build = buildFor(core.build, undefined, false, handlers);
  // The host's program is fishc's own, and calls std's internal server.
  core.engineHook = !handlers;
  // The handlers are checked with std's dev section, which no other build of the program shares.
  core.checkCache = false;
  const made = compiledIn(
    newCompilation(core),
    src,
    file,
    false,
    "unwind",
    false,
    false,
    false,
    looked,
  );
  const pieces: Ref<string[]> = made.ir;
  const ir = pieces.join("\n");
  const checked: Ref<Checked> = made.checked;
  if (rustShim(made.loaded.rust, checked) !== undefined)
    throw new Error(
      "fishc dev: a program calling Rust isn't reloaded in place yet; run it with 'fishc watch'",
    );
  const target = hostTarget();
  const darwin = process.platform === "darwin";
  let building = together(newSession(), caches);
  let objects: string[] = [];
  for (const o of cachedObjects(
    building,
    runtimeUnits(pieces, false, handlers, copyTarget(target), false, false, []),
  ))
    objects.push(o);
  for (const o of mathObjects(building, [...target.compile])) objects.push(o);
  // Each load's own calls stay its own, never bound to a later load's or the host's.
  const shared: string[] = !handlers
    ? []
    : darwin
      ? ["-shared", "-fPIC"]
      : ["-shared", "-fPIC", "-Wl,-Bsymbolic"];
  const dl: string[] = darwin ? [] : ["-ldl"];
  const dir = scratchDir("fishc-dev-");
  try {
    const c = join(dir, "glue.c");
    writeFileSync(c, glue);
    run(
      [
        "clang",
        ...target.compile,
        ...target.link,
        ...shared,
        "-x",
        "ir",
        "-",
        "-x",
        "c",
        c,
        "-x",
        "none",
        ...objects,
        "-funwind-tables",
        ...threading(target),
        "-o",
        out,
        "-O0",
        "-lm",
        ...runtimeLinks(pieces, target),
        ...dl,
      ],
      ir,
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  let routes: string[] = [];
  if (handlers) {
    const found = operationsOf(checked.tables);
    for (const o of found.operations)
      routes.push(`${o.method.toUpperCase()} ${o.path}`);
  }
  return {
    warnings: made.checked.warnings,
    shapes: handlers ? stateShapes(ir) : "",
    routes,
  };
}

// What one of `fishc dev`'s builds takes: the source, where the build goes, and --locked.
type DevBuild = { file: string; out: string; locked: boolean };

// The host `fishc dev` serves through, built once from its generated source.
function devHost(b: Ref<DevBuild>): boolean {
  try {
    let looked: string[] = [];
    buildDev(
      sessionWith(b.locked, false),
      b.file,
      b.out,
      HOST_C,
      false,
      looked,
    );
    return true;
  } catch (e) {
    console.error(`fishc: ${(e as { message: string }).message}`);
    return false;
  }
}

// One build of the handlers at `out`, its warnings or error shown as `fishc watch` shows them.
function devHandlers(b: Ref<DevBuild>, out: string): Handlers {
  let loaded: string[] = [];
  try {
    const made = buildDev(
      sessionWith(b.locked, false),
      b.file,
      out,
      HANDLERS_C,
      true,
      loaded,
    );
    for (const w of made.warnings)
      console.error(painted(w, b.file, textOf(b.file), "warning"));
    return { built: true, loaded, shapes: made.shapes, routes: made.routes };
  } catch (e) {
    if (e instanceof CompileError)
      console.error(painted(e, b.file, textOf(b.file)));
    else console.error(`fishc: ${(e as { message: string }).message}`);
    return { built: false, loaded, shapes: "", routes: [] };
  }
}

// A microcontroller build: the program's IR and the board file linked by lld at `out` as one
// ELF image, with no runtime. A panic halts, so the build's panics abort. A symbol the link
// doesn't find is something the program needs from a runtime there isn't, said by name.
/** @throws {CompileError | Error | IoError | JsonError} */
function buildBareMetal(
  session: BuildSession,
  file: string,
  out: string,
  release: boolean,
  target: Target,
  arena: usize | undefined,
  debug: boolean,
): CompileError[] {
  const src = readFileSync(file, "utf8");
  let { core } = apart(session);
  core.build = buildFor(core.build, target.triple, release);
  let looked: string[] = [];
  const made = compiledIn(
    newCompilation(core),
    src,
    file,
    release,
    "abort",
    false,
    false,
    debug,
    looked,
  );
  // A debug build's frame chain is thread-local, and a board runs one thread with no TLS.
  const ir = made.ir
    .join("\n")
    .replace(
      "@fsh_rt_frames = external thread_local global ptr",
      "@fsh_rt_frames = global ptr null",
    );
  const dir = scratchDir("fishc-mcu-");
  try {
    const boardFsh = join(dir, "board.fsh");
    const boardIr = join(dir, "board.ll");
    const startup = join(dir, "startup.c");
    const script = join(dir, "link.ld");
    const boardText = boardSource(arena);
    writeFileSync(boardFsh, boardText);
    let boardCore = newSession();
    boardCore.build = buildFor(boardCore.build, target.triple, release);
    let boardLooked: string[] = [];
    const boardMade = compiledIn(
      newCompilation(boardCore),
      boardText,
      boardFsh,
      release,
      "abort",
      true,
      false,
      debug,
      boardLooked,
    );
    writeFileSync(
      boardIr,
      boardMade.ir
        .join("\n")
        .replace(
          "@fsh_rt_frames = external thread_local global ptr",
          "@fsh_rt_frames = global ptr null",
        ),
    );
    writeFileSync(startup, startupShim(arena));
    writeFileSync(script, linkerScript(target.triple));
    const none: string[] = [];
    const args = [
      target.cc ?? "clang",
      ...target.compile,
      "-x",
      "ir",
      "-",
      boardIr,
      "-x",
      "c",
      startup,
      "-x",
      "none",
      `-Wl,-T,${script}`,
      ...target.link,
      "-o",
      out,
      release ? "-O2" : "-O0",
      ...(debug ? ["-g"] : none),
    ];
    const done = spawnSync(args[0]!, args.slice(1), { input: ir });
    if (done.status !== 0) {
      const err = new TextDecoder().decode(done.stderr);
      let missing: string[] = [];
      for (const m of err.matchAll(/undefined symbol: ([\w.$]+)/g))
        missing.push(m[1]!);
      if (missing.length > 0)
        throw new Error(
          bareMetalRefusal(target.triple, missing, arena !== undefined),
        );
      throw new Error(`clang failed:\n${err}`);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  return made.checked.warnings;
}

// A unikernel build: the program's IR, the pure-Fish unikernel board library, and the hardware
// boot shim linked by lld at `out` as a single 64-bit bare-metal ELF image for QEMU or Firecracker.
/** @throws {CompileError | Error | IoError | JsonError} */
function buildUnikernel(
  session: BuildSession,
  file: string,
  out: string,
  release: boolean,
  target: Target,
  arena: usize | undefined,
  debug: boolean,
): CompileError[] {
  const src = readFileSync(file, "utf8");
  let { core } = apart(session);
  core.build = buildFor(core.build, target.triple, release);
  let looked: string[] = [];
  const made = compiledIn(
    newCompilation(core),
    src,
    file,
    release,
    "abort",
    false,
    false,
    debug,
    looked,
  );
  // A unikernel runs single-core with no TLS; replace thread_local frame chain with a plain global.
  const ir = made.ir
    .join("\n")
    .replace(
      "@fsh_rt_frames = external thread_local global ptr",
      "@fsh_rt_frames = global ptr null",
    );
  const arenaSize = arena ?? DEFAULT_UNIKERNEL_ARENA;
  const dir = scratchDir("fishc-unikernel-");
  try {
    const boardFsh = join(dir, "board.fsh");
    const boardIr = join(dir, "board.ll");
    const startup = join(dir, "startup.c");
    const script = join(dir, "link.ld");
    const boardText = unikernelBoardSource(arenaSize);
    writeFileSync(boardFsh, boardText);
    let boardCore = newSession();
    boardCore.build = buildFor(boardCore.build, target.triple, release);
    let boardLooked: string[] = [];
    const boardMade = compiledIn(
      newCompilation(boardCore),
      boardText,
      boardFsh,
      release,
      "abort",
      true,
      false,
      debug,
      boardLooked,
    );
    writeFileSync(
      boardIr,
      boardMade.ir
        .join("\n")
        .replace(
          "@fsh_rt_frames = external thread_local global ptr",
          "@fsh_rt_frames = global ptr null",
        ),
    );
    writeFileSync(startup, unikernelStartupShim(arenaSize));
    writeFileSync(script, unikernelLinkerScript(target.triple));
    const none: string[] = [];
    const args = [
      target.cc ?? "clang",
      ...target.compile,
      "-x",
      "ir",
      "-",
      boardIr,
      "-x",
      "c",
      startup,
      "-x",
      "none",
      `-Wl,-T,${script}`,
      ...target.link,
      "-o",
      out,
      release ? "-O2" : "-O0",
      ...(debug ? ["-g"] : none),
    ];
    const done = spawnSync(args[0]!, args.slice(1), { input: ir });
    if (done.status !== 0) {
      const err = new TextDecoder().decode(done.stderr);
      let missing: string[] = [];
      for (const m of err.matchAll(/undefined symbol: ([\w.$]+)/g))
        missing.push(m[1]!);
      if (missing.length > 0)
        throw new Error(unikernelRefusal(target.triple, missing));
      throw new Error(`clang failed:\n${err}`);
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  return made.checked.warnings;
}

// Runs a command to its end with `stdin` as its input when given, throwing its stderr if it fails.
/** @throws {Error | IoError} */
function run(args: string[], stdin?: string): void {
  const command = args[0]!;
  const done =
    stdin === undefined
      ? spawnSync(args[0]!, args.slice(1))
      : spawnSync(args[0]!, args.slice(1), { input: stdin });
  if (done.status !== 0)
    throw new Error(
      `${command} failed:\n${new TextDecoder().decode(done.stderr)}`,
    );
}

// The version of the package holding `file`, for a library's build files; a file in no package, or
// one whose manifest doesn't read, is 0.0.0.
function packageVersion(file: string): string {
  const manifest = findManifest(dirname(resolve(file)));
  if (manifest === undefined) return "0.0.0";
  try {
    return loadManifest(manifest).version;
  } catch (_e) {
    return "0.0.0";
  }
}

// A C header declaring a library's exports, usable from C and C++, after the `@c` structs and
// C-like enums they take and give, each before any struct holding it. A parameter named like a C
// keyword is left unnamed, as C allows. An enum's members are prefixed with its name, since C's
// enumerators share one scope.
function header(
  name: string,
  tables: Ref<Tables>,
  exports: Ref<Ref<Instance>[]>,
): string {
  const guard = `${/^[A-Za-z]/.test(name) ? "" : "FISH_"}${name.toUpperCase().replace(/[^A-Z0-9]/g, "_")}_H`;
  let types: string[] = [];
  let seen = new Set<string>();
  let lines: string[] = [];
  for (const i of exports) {
    let params: string[] = [];
    for (const p of bodyOf(tables.arenas, i).params) {
      const local = tables.arenas.localOf(i.locals.get(p)!);
      declareType(tables.typing, local.type, types, seen);
      const c = cType(tables.typing, local.type);
      const named =
        /^[A-Za-z_][A-Za-z0-9_]*$/.test(local.name) &&
        !C_KEYWORDS.has(local.name);
      params.push(named ? `${c}${c.endsWith("*") ? "" : " "}${local.name}` : c);
    }
    declareType(tables.typing, i.returns, types, seen);
    const returned = cType(tables.typing, i.returns);
    lines.push(
      `${returned}${returned.endsWith("*") ? "" : " "}${bodyOf(tables.arenas, i).name}(${params.length > 0 ? params.join(", ") : "void"});`,
    );
  }
  return [
    `#ifndef ${guard}`,
    `#define ${guard}`,
    "",
    "#include <stdbool.h>",
    "#include <stddef.h>",
    "#include <stdint.h>",
    "",
    "#ifdef __cplusplus",
    'extern "C" {',
    "#endif",
    "",
    ...types,
    ...lines,
    "",
    "#ifdef __cplusplus",
    "}",
    "#endif",
    "",
    `#endif`,
    "",
  ].join("\n");
}

// The C definition of the `@c` struct or C-like enum `t` is, or of the one a pointer points to,
// added to `types` once, after those of the structs its fields hold by value.
function declareType(
  typing: Ref<Typing>,
  t: Type,
  types: Mut<string[]>,
  seen: Mut<Set<string>>,
): void {
  if (typeof t === "string") return;
  const r = typing.rec(t);
  if (r.kind === "pointer" || r.kind === "fixed") {
    declareType(typing, r.kind === "pointer" ? r.to : r.element, types, seen);
    return;
  }
  const members = cEnumMembers(typing, t);
  const enumName =
    members !== undefined ? enumOf(typing, members[0]!) : undefined;
  if (r.kind !== "class" && enumName === undefined) return;
  const named = enumName ?? (r.kind === "class" ? r.name : "");
  if (seen.has(named)) return;
  seen.add(named);
  if (members !== undefined) {
    let ordered = [...members];
    ordered.sort((a, b) => (a as i64) - (b as i64));
    let lines = [`typedef enum ${named} {`];
    for (const m of ordered) {
      const l = typing.rec(m);
      if (l.kind === "literal" && l.owner !== undefined)
        lines.push(`  ${named}_${l.owner.member} = ${literalText(l.value)},`);
    }
    lines.push(`} ${named};`);
    lines.push("");
    for (const l of lines) types.push(l);
    return;
  }
  if (r.kind !== "class") return;
  const kw = r.cUnion === true ? "union" : "struct";
  // Declared ahead of its fields, so a field pointing back at it names it.
  types.push(`typedef ${kw} ${named} ${named};`);
  let fields: string[] = [];
  for (const f of r.fields) {
    declareType(typing, f.type, types, seen);
    let held = f.type;
    let dims = "";
    while (typeof held !== "string" && typing.rec(held).kind === "fixed") {
      const fixed = typing.rec(held);
      if (fixed.kind !== "fixed") break;
      dims += `[${fixed.size}]`;
      held = fixed.element;
    }
    const c = cType(typing, held);
    const field =
      /^[A-Za-z_][A-Za-z0-9_]*$/.test(f.name) && !C_KEYWORDS.has(f.name)
        ? f.name
        : `${f.name.replace(/[^A-Za-z0-9_]/g, "_")}_`;
    const fAlign = f.align !== undefined ? `_Alignas(${f.align}) ` : "";
    fields.push(`  ${fAlign}${c}${c.endsWith("*") ? "" : " "}${field}${dims};`);
  }
  const tAlign =
    r.align !== undefined ? `__attribute__((aligned(${r.align}))) ` : "";
  for (const l of [`${kw} ${tAlign}${named} {`, ...fields, "};", ""])
    types.push(l);
}

// The enum a C-like enum's member belongs to.
function enumOf(typing: Ref<Typing>, m: LiteralType): string | undefined {
  const r = typing.rec(m);
  return r.kind === "literal" ? r.owner?.enum : undefined;
}

// How C names a type that crosses to it. A raw pointer's target is `const` unless it is a
// `MutPtr`, after the `*` when the target is itself a pointer; a target C has no name for is
// `void`. A `@c` struct and a C-like enum are named as the header declares them.
function cType(typing: Ref<Typing>, t: Type): string {
  if (typeof t !== "string") {
    const members = cEnumMembers(typing, t);
    if (members !== undefined) return enumOf(typing, members[0]!) ?? "int";
    const r = typing.rec(t);
    if (r.kind === "class" && r.c === true) return r.name;
    if (r.kind !== "pointer") return "void";
    const to = cType(typing, r.to);
    const pointer =
      typeof r.to !== "string" && typing.kindOf(r.to) === "pointer";
    const target = r.mutable ? to : pointer ? `${to}const` : `const ${to}`;
    return `${target}${target.endsWith("*") ? "" : " "}*`;
  }
  const names = new Map<string, string>([
    ["boolean", "bool"],
    ["f32", "float"],
    ["f64", "double"],
    ["usize", "size_t"],
    ["isize", "ptrdiff_t"],
  ]);
  const known = names.get(t);
  if (known !== undefined) return known;
  if (/^[iu](8|16|32|64|128)$/.test(t))
    return t.startsWith("u") ? `uint${t.slice(1)}_t` : `int${t.slice(1)}_t`;
  return "void";
}

// Compiles `file` to a native executable at `out`, piping the IR through clang and linking the
// cached runtime objects.
// `links` names the C libraries the program's declared functions come from. With `leaks`, the
// program reports at exit what it never freed, by where it was allocated. Gives the warnings.
/** @throws {CompileError | Error | IoError | JsonError} */
export function build(
  session: BuildSession,
  file: string,
  out: string,
  release = false,
  panic: Panic = "unwind",
  links: string[] = [],
  target: Target = hostTarget(),
  leaks = false,
  debug = false,
  profile: Profiling = false,
  sim = false,
  extraObjects: string[] = [],
): CompileError[] {
  let looked: string[] = [];
  return built(
    session,
    file,
    out,
    release,
    panic,
    [...links],
    target,
    leaks,
    debug,
    looked,
    profile,
    false,
    sim,
    undefined,
    false,
    undefined,
    extraObjects,
  ).warnings;
}

function profileKey(profile: Profiling): string {
  return profile === "heap" || profile === "trace" || profile === "copies"
    ? profile
    : profile
      ? "cpu"
      : "none";
}

function buildFlagsKey(build: Ref<BuildInfo | undefined>): string {
  if (build === undefined || build!.flags.length === 0) return "";
  let parts: string[] = [];
  for (const f of build!.flags)
    parts.push(f.value === null ? f.name.clone() : `${f.name}=${f.value!}`);
  parts.sort();
  return parts.join("\0");
}

// Manifest flags describing the ABI and compiler configuration for reusable split units.
function manifestFlags(
  cc: string,
  layoutSeed: u64 | undefined,
  runtimeUnitsKey: string,
  build: Ref<BuildInfo | undefined>,
  target: Ref<Target>,
  release: boolean,
  debug: boolean,
  leaks: boolean,
  panic: Panic,
  profile: Profiling,
  hotPatch: boolean,
): UnitManifestFlags {
  const overflowChecks =
    build !== undefined && build!.overflowChecks !== undefined
      ? build!.overflowChecks!
      : !release;
  return {
    target: target.triple.clone(),
    release,
    debug,
    leaks,
    sanitize: target.sanitize === undefined ? "" : target.sanitize!.clone(),
    panic: panic === "abort" ? "abort" : "unwind",
    cc: cc.clone(),
    compileFlags: target.compile.join(" "),
    layoutSeed: layoutSeed === undefined ? "" : `${layoutSeed!}`,
    runtimeUnits: runtimeUnitsKey.clone(),
    profile: profileKey(profile),
    hotPatch,
    overflowChecks,
    opt: target.opt === undefined ? "" : target.opt!.clone(),
    size: target.size === true,
    ownership: target.ownership === true,
    buildFlags: buildFlagsKey(build),
    compilerFingerprint: compilerFingerprint(),
  };
}

type SamplePgoInput = { path: string; decoded: DecodedPprof };

function remapPartSymbols(
  symbols: PartSymbols,
  renames: Ref<Map<string, string>>,
): PartSymbols {
  const mapList = (list: Ref<string[]>): string[] => {
    let out: string[] = [];
    for (const s of list) out.push(renames.get(s) ?? s);
    return out;
  };
  let byFile = new Map<string, string[]>();
  for (const [k, v] of symbols.byFile) byFile.set(k, mapList(v));
  return {
    std: mapList(symbols.std),
    own: mapList(symbols.own),
    byFile,
    ms: symbols.ms,
  };
}

// `build`, giving the session back, with its caches and the build's timings. `looked` is given the
// files the program was read from, or looked for, even when it doesn't build.
/** @throws {CompileError | Error | IoError | JsonError} */
export function built(
  session: BuildSession,
  file: string,
  out: string,
  release: boolean,
  panic: Panic,
  links: string[],
  target: Target,
  leaks: boolean,
  debug: boolean,
  looked: Mut<string[]>,
  profile: Profiling = false,
  hotPatch: boolean = false,
  sim: boolean = false,
  samplePgo: SamplePgoInput | undefined = undefined,
  fnReach: boolean = false,
  emitManifest?: string,
  extraObjects: string[] = [],
): {
  warnings: CompileError[];
  session: BuildSession;
  tls: boolean;
  npm: NpmPart[];
} {
  let { core, caches } = apart(session);
  core.build = buildFor(core.build, target.triple, release);
  let libs = links;
  let ready = readied(
    core,
    caches,
    file,
    release,
    panic,
    leaks,
    debug,
    looked,
    libs,
    target,
    profile,
    hotPatch,
    sim,
    samplePgo,
    fnReach,
    emitManifest !== undefined,
  );
  let {
    natives,
    split,
    shim,
    warnings,
    building,
    names,
    npm,
    sources,
    sampleTarget,
    streamPool,
  } = ready;
  let preparedUnits: PreparedUnitInfo[] = [];
  let programDefs = new Set<string>();
  try {
    if (emitManifest !== undefined) {
      preparedUnits = prepareManifestUnits(split.cached);
      programDefs = irDefinedSymbols(split.program);
    }
  } catch (e) {
    if (streamPool !== undefined) streamPool.abort();
    throw e;
  }
  const hasSampleTarget = sampleTarget !== undefined;
  const effectiveTarget = sampleTarget ?? target;
  const collected = linked(
    building,
    natives,
    split,
    out,
    release,
    libs,
    shim,
    effectiveTarget,
    leaks,
    debug,
    undefined,
    extraObjects,
    emitManifest !== undefined,
    streamPool,
  );
  if (emitManifest !== undefined) {
    const rtKey =
      building.runtimeUnits === undefined
        ? ""
        : runtimeUnitCacheKey(building.runtimeUnits!);
    const flags = manifestFlags(
      effectiveTarget.cc ?? building.cc ?? "clang",
      building.layoutSeed,
      rtKey,
      building.build,
      effectiveTarget,
      release,
      debug || hasSampleTarget,
      leaks,
      panic,
      profile,
      hotPatch,
    );
    const manifest = finalizeUnitManifest(
      flags,
      sources,
      preparedUnits,
      collected,
      programDefs,
    );
    writeUnitManifest(emitManifest!, manifest);
  }
  writeFileSync(`${out}.fshnames`, names);
  return { warnings, session: building, tls: natives.tls, npm };
}

// A build up to its IR and how clang takes it, which is all linking reads. A function of its own
// so the checked program, the loaded files and the IR, which only `fishc watch` keeps for its next
// build, are dropped as it returns: clang then compiles with nothing of them held beside it.
/** @throws {CompileError | Error | IoError | JsonError} */
function readied(
  core: Session,
  caches: Caches,
  file: string,
  release: boolean,
  panic: Panic,
  leaks: boolean,
  debug: boolean,
  looked: Mut<string[]>,
  links: Mut<string[]>,
  target: Ref<Target>,
  profile: Profiling = false,
  hotPatch: boolean = false,
  sim: boolean = false,
  samplePgo: SamplePgoInput | undefined = undefined,
  fnReach: boolean = false,
  emitManifest: boolean = false,
): {
  natives: Natives;
  split: { cached: Unit[]; program: string; times: [string, f64][] };
  shim: Shim | undefined;
  warnings: CompileError[];
  building: BuildSession;
  names: string;
  npm: NpmPart[];
  sources: string[];
  sampleTarget: Target | undefined;
  streamPool: StreamingClangPool | undefined;
} {
  let queries = new Queries(file, undefined, new Map<string, string>());
  let given = core;
  given.build = buildFor(given.build, undefined, release);
  given.plain = true;
  // Whether arithmetic overflow panics: a profile or a flag can set it either way, else only a dev build checks.
  const checks = given.build?.overflowChecks ?? !release;
  let prepared = queries.prepared(given, looked);
  let sourcePaths: string[] = [];
  if (emitManifest) {
    for (const m of prepared.loaded.modules) {
      if (!m.path.startsWith("std:") && existsSync(m.path))
        sourcePaths.push(m.path.clone());
    }
  }
  // The C libraries its packages declare are read before the output cache, so a kept build links them.
  for (const l of packageLinks(prepared.loaded.fish, []))
    if (!links.includes(l)) links.push(l);
  // An unchanged program built the same way links from what its last build kept, unchecked.
  const sandboxed =
    (prepared.compilation.session.sandbox !== undefined &&
      prepared.compilation.session.sandbox!.enabled) ||
    (prepared.loaded.fish !== undefined &&
      prepared.loaded.fish!.some(
        (p) =>
          p.manifest.isolated === true ||
          p.manifest.dependencies.some((d) => d.isolated === true) ||
          (p.manifest.devDependencies !== undefined &&
            p.manifest.devDependencies!.some((d) => d.isolated === true)),
      ));
  const targetKey =
    target.lto !== undefined
      ? `${target.triple}\0${target.compile.join(" ")}\0lto=${target.lto!}`
      : `${target.triple}\0${target.compile.join(" ")}`;
  const key =
    prepared.key === "" ||
    prepared.compilation.session.verifyContracts === true ||
    sandboxed ||
    hotPatch ||
    fnReach ||
    emitManifest ||
    samplePgo !== undefined ||
    prepared.compilation.session.reachableOnly !== true
      ? ""
      : outputKey(
          prepared.key,
          targetKey,
          target.sanitize,
          release,
          panic,
          leaks,
          debug,
          profile === "heap" || profile === "trace" || profile === "copies"
            ? profile
            : profile
              ? "cpu"
              : "none",
          checks,
        );
  const found = key === "" ? undefined : readOutput(key);
  if (found !== undefined) {
    const cached = linkedFrom(
      found!,
      prepared,
      caches,
      release,
      target,
      leaks,
      profile,
      sim,
    );
    return {
      natives: cached.natives,
      split: cached.split,
      shim: cached.shim,
      warnings: cached.warnings,
      building: cached.building,
      names: cached.names,
      npm: cached.npm,
      sources: sourcePaths,
      sampleTarget: undefined,
      streamPool: undefined,
    };
  }
  const sampleMode = samplePgo !== undefined;
  const forceSplit = emitManifest || (release && target.lto === "thin");
  const isNativeBackend =
    (caches.backend ?? DEFAULT_BACKEND) === "native" &&
    !release &&
    !leaks &&
    target.triple === "" &&
    target.sanitize === undefined &&
    target.ownership !== true &&
    (process.platform === "darwin" || process.platform === "linux") &&
    (process.arch === "arm64" || process.arch === "x64");
  const canStream =
    process.env.FISH_STREAM_CLANG !== "0" &&
    !debug &&
    !sampleMode &&
    !instruments(target) &&
    !hotPatch &&
    !fnReach &&
    prepared.loaded.packages.length === 0 &&
    prepared.compilation.session.timings?.stop === undefined &&
    !isNativeBackend;

  if (canStream) {
    const keeping = key !== "" && prepared.loaded.rust.length === 0;
    const unitArgs = [
      ...target.compile,
      "-x",
      "ir",
      "-",
      ...optimization(release, target),
      ...thinLtoCompileFlags(release, target),
      "-funwind-tables",
    ];
    const sinkHolder = shared(
      new PoolSinkHolder({
        pools: [
          new StreamingClangPool({
            cc: target.cc ?? caches.cc ?? "clang",
          }),
        ],
        poolSession: {
          ...newSession(),
          clang: caches.clang,
          clangCc: caches.clangCc,
          cc: target.cc ?? caches.cc,
          digests: caches.digests.clone(),
          layoutSeed: prepared.compilation.session.layoutSeed,
          runtimeUnits:
            prepared.compilation.session.runtimeUnits === undefined
              ? undefined
              : copyRuntimeUnitOverrides(
                  prepared.compilation.session.runtimeUnits!,
                ),
        },
        unitArgs,
        keeping,
        emitManifest,
        cachedUnits: [],
        poolError: undefined,
      }),
    );
    try {
      const streamCfg: StreamConfig = {
        limit: UNIT_LENGTH,
        unwind: withoutGlobalIsel(release, target),
        fold: release,
        forceSplit,
        deferUntilBytes: release && !forceSplit ? RELEASE_MODULE_LENGTH : 0,
      };
      let start = queries.checkedPrepared(prepared);
      const failed = start.checked.tables.session.failed;
      start.checked.tables.session.failed = undefined;
      const sources = [...start.loaded.sources];
      const namesForErr = copyNames(start.checked.tables.names);
      const startedCg = stageStart(start.checked.tables.session);
      let sinkDyn: Dyn<UnitSink> = new PoolUnitSink(sinkHolder.clone());
      let done = codegenSourcedWithSink(
        start.checked,
        {
          src: readFileSync(file, "utf8"),
          file,
          release,
          panic,
          library: false,
          sources,
          leaks,
          profile,
          debug,
          sampleProfile: sampleMode,
          failed,
          prior: undefined,
          rechecked: start.rechecked,
          keep: false,
          records: true,
          holds: 0 as usize,
          hotPatch,
          fnReach,
          stream: streamCfg,
        },
        namesForErr,
        start.loaded.sources,
        sinkDyn,
      );
      stageEnd(done.checked.tables.session, "codegen", startedCg);
      stopAfter(done.checked.tables.session, "codegen");
      const taken = sinkHolder.lock.update(
        (
          s,
        ): {
          pool: StreamingClangPool | undefined;
          cachedUnits: Unit[];
          poolError: string | undefined;
          clang: string | undefined;
          clangCc: string | undefined;
          joined: boolean;
        } => {
          const p = s.pools.pop();
          const cu = s.cachedUnits.splice(0);
          return {
            pool: p,
            cachedUnits: cu,
            poolError: s.poolError,
            clang: s.poolSession.clang,
            clangCc: s.poolSession.clangCc,
            joined: s.poolSession.joined === true,
          };
        },
      );
      let pool = taken.pool;
      try {
        if (taken.poolError !== undefined) throw new Error(taken.poolError!);
        const shim = rustShim(start.loaded.rust, done.checked);
        if (shim !== undefined) refuseForeignRust(target);
        const names = namesTable(done.checked, done.helpers);
        const warnings = [...done.checked.warnings];
        let session = done.checked.tables.session;
        const streamed = done.streamed!;
        const marks = runtimeMarks(streamed.marks);
        const split: {
          cached: Unit[];
          program: string;
          times: [string, f64][];
        } = streamed.splitMode
          ? { cached: taken.cachedUnits, program: streamed.program, times: [] }
          : { cached: [], program: streamed.program, times: [] };
        if (!streamed.splitMode && pool !== undefined) pool.abort();
        if (keeping && streamed.splitMode)
          writeOutput(
            key,
            split.cached,
            split.program,
            marks,
            names,
            warnings,
          );
        let building = together(session, caches);
        if (taken.clang !== undefined) {
          building.clang = taken.clang;
          building.clangCc = taken.clangCc;
        }
        if (taken.joined) building.joined = true;
        if (building.timings !== undefined && pool !== undefined) {
          building.timings!.objects.cached += pool.cached;
          for (const b of pool.built)
            building.timings!.objects.built.push(b);
        }
        let chosen: string[] = [marks];
        if (callsIdentity([marks])) {
          chosen.push(
            `; ${createHash("sha256").update(split.program).digest("hex")}`,
          );
          for (const eu of streamed.units) chosen.push(`; ${eu.digest}`);
        }
        const natives = nativesOf(
          chosen,
          release,
          target,
          leaks,
          profile,
          building.runtimeUnits ?? [],
          sim,
        );
        if (emitManifest) {
          for (const p of looked) {
            if (!p.startsWith("std:") && existsSync(p))
              sourcePaths.push(p.clone());
          }
        }
        return {
          natives,
          split,
          shim,
          warnings,
          building,
          names,
          npm: npmPartsIn(linesWith([marks], NPM_MARK)),
          sources: sourcePaths,
          sampleTarget: undefined,
          streamPool: streamed.splitMode ? pool : undefined,
        };
      } catch (e) {
        if (pool !== undefined) pool.abort();
        throw e;
      }
    } catch (e) {
      sinkHolder.lock.update((s): void => {
        if (s.pools.length > 0) s.pools[0]!.abort();
      });
      throw e;
    }
  }

  let made = generatedKept(
    queries.checkedPrepared(prepared),
    file,
    release,
    panic,
    leaks,
    debug,
    false,
    false,
    profile,
    // Debug info and a sanitizer rewrite the whole text. Any smaller program is held whole, which a
    // release build takes as one module.
    debug || sampleMode || instruments(target) || hotPatch
      ? 0
      : RELEASE_MODULE_LENGTH,
    hotPatch,
    sampleMode,
    fnReach,
  );
  const instrumenting = stageStart(made.kept.checked.tables.session);
  let ir = instrumentedPieces(made.ir, target);
  let sampleTarget: Target | undefined = undefined;
  let spgoRenames: Map<string, string> | undefined = undefined;
  if (samplePgo !== undefined) {
    const rewritten = rewriteIrForSamplePgo(ir.join("\n"));
    ir = [rewritten.ir];
    spgoRenames = rewritten.renames;
    const sampleRes = buildSampleProfile(
      samplePgo.decoded,
      rewritten.functions,
    );
    console.error(formatSampleCoverage(sampleRes, samplePgo.path));
    if (sampleRes.matchedSamples > 0 && sampleRes.profileText !== "") {
      // Content-addressed under cacheDir()/pgo so repeated builds with the same sample profile
      // reuse cached split IR objects rather than bloating cacheDir()/objects/ with random paths.
      const pgoDir = join(cacheDir(), "pgo");
      mkdirSync(pgoDir, { recursive: true });
      const digest = createHash("sha256")
        .update(sampleRes.profileText)
        .digest("hex")
        .slice(0, 16);
      const profPath = join(pgoDir, `${digest}.sample.prof`);
      if (!existsSync(profPath)) {
        const tmpPath = `${profPath}.${process.pid}.${Date.now()}.tmp`;
        try {
          writeFileSync(tmpPath, sampleRes.profileText);
          renameSync(tmpPath, profPath);
        } catch (e) {
          rmSync(tmpPath, { force: true });
          throw e;
        }
      }
      sampleTarget = withFlags(copyTarget(target), [
        `-fprofile-sample-use=${profPath}`,
        "-Wno-backend-plugin",
      ]);
    }
  }
  const effectiveTarget =
    sampleTarget !== undefined
      ? copyTarget(sampleTarget)
      : copyTarget(target);
  const shim = rustShim(made.kept.loaded.rust, made.kept.checked);
  if (shim !== undefined) refuseForeignRust(effectiveTarget);
  stageEnd(made.kept.checked.tables.session, "instrument", instrumenting);
  const splitting = stageStart(made.kept.checked.tables.session);
  const rawSymbols = partSymbols(
    ir,
    made.kept.checked,
    release,
    debug || sampleMode,
    forceSplit,
  );
  const symbols =
    spgoRenames !== undefined
      ? remapPartSymbols(rawSymbols, spgoRenames)
      : rawSymbols;
  const names = namesTable(made.kept.checked, made.helpers);
  // The checked program and the loaded files are dropped here, so the split's copies of the IR
  // take the memory they held.
  let session = sessionOf(made.kept);
  // The lines kept of the functions the IR has only the first lines of stand for them.
  const marks = runtimeMarks([...ir, ...made.defines.marks]);
  // A build calling Rust keeps nothing: its shim's library lives outside this cache.
  const keeping = key !== "" && shim === undefined;
  const split = parts(
    ir,
    symbols,
    release,
    effectiveTarget,
    debug || sampleMode,
    made.defines,
    keeping,
    forceSplit,
  );
  stageEnd(session, "split", splitting);
  if (session.timings !== undefined)
    for (const [name, ms] of split.times) session.timings!.ms.set(name, ms);
  if (keeping)
    writeOutput(key, split.cached, split.program, marks, names, made.warnings);
  const building = together(session, caches);
  // C runtime units do not carry Fish sample profiles; keep them on the base target so they
  // hit the shared runtime object cache.
  const natives = nativesOf(
    chosenBy(marks, split),
    release,
    target,
    leaks,
    profile,
    building.runtimeUnits ?? [],
    sim,
  );
  if (emitManifest) {
    for (const p of looked) {
      if (!p.startsWith("std:") && existsSync(p)) sourcePaths.push(p.clone());
    }
  }
  return {
    natives,
    split,
    shim,
    warnings: made.warnings,
    building,
    names,
    npm: npmPartsIn(linesWith([marks], NPM_MARK)),
    sources: sourcePaths,
    sampleTarget,
    streamPool: undefined,
  };
}

// What `readied` gives, from a build's kept output: the runtime's units are chosen again from the
// IR lines that choose them, so a library installed or removed since is found as a fresh build
// would find it.
/** @throws {IoError} */
function linkedFrom(
  found: Output,
  prepared: Prepared,
  caches: Caches,
  release: boolean,
  target: Ref<Target>,
  leaks: boolean,
  profile: Profiling,
  sim: boolean = false,
): {
  natives: Natives;
  split: { cached: Unit[]; program: string; times: [string, f64][] };
  shim: Shim | undefined;
  warnings: CompileError[];
  building: BuildSession;
  names: string;
  npm: NpmPart[];
  sources: string[];
} {
  let { compilation } = prepared;
  let session = compilation.session;
  if (session.timings !== undefined)
    session.timings!.notes.set("check", "output cache hit");
  const npm = npmPartsIn(linesWith([found.marks], NPM_MARK));
  const times: [string, f64][] = [];
  const split = { cached: found.units, program: found.program, times };
  let warnings = found.warnings;
  for (let i: usize = 0; i < warnings.length; i++)
    warnings[i]!.sources = [...prepared.loaded.sources];
  return {
    natives: nativesOf(
      chosenBy(found.marks, split),
      release,
      target,
      leaks,
      profile,
      session.runtimeUnits ?? [],
      sim,
    ),
    split,
    shim: undefined,
    warnings,
    building: together(session, caches),
    names: found.names,
    npm,
    sources: [],
  };
}

// The IR's lines `nativesOf` chooses the runtime's units and libraries from: every line of C and
// every npm package the module carries, and for each runtime function one line calling it, or the
// first naming it when none does. The compiler's own IR calls them on about 470,000 lines.
export function runtimeMarks(ir: Ref<string[]>): string {
  let out: string[] = [];
  for (const name of ["fsh_rt_", "fsh_uni_", "fsh_build_"])
    for (const line of firstUses(ir, name)) out.push(line);
  for (const mark of ["; fsh.c ", NPM_MARK])
    for (const line of linesWith(ir, mark))
      if (line.startsWith(mark)) out.push(line);
  return out.join("\n");
}

// What `nativesOf` reads for a split build: its marks, and when the program reads process.build, a
// digest of each unit, which its hash is made of. A build from a kept output so gives the hash the
// build that kept it gave, and the whole IR is never hashed at once, which stage 0's `Hash` holds
// in memory until the digest.
/** @throws {IoError} */
function chosenBy(
  marks: string,
  split: Ref<{ cached: Unit[]; program: string }>,
): string[] {
  let out = [marks];
  if (!callsIdentity([marks])) return out;
  const digest = (text: string) =>
    `; ${createHash("sha256").update(text).digest("hex")}`;
  out.push(digest(split.program));
  for (const u of split.cached) out.push(digest(unitText(u)));
  return out;
}

// For each symbol starting with `prefix` the IR names outside its comments, the first line calling
// it, after the first naming it when that one is no call.
function firstUses(pieces: Ref<string[]>, prefix: string): string[] {
  let out: string[] = [];
  let named = new Set<string>();
  let called = new Set<string>();
  for (const ir of pieces) {
    let at = ir.indexOf(prefix);
    while (at >= 0) {
      let end = (at as usize) + prefix.length;
      while (end < ir.length && wordCode(ir.charCodeAt(end))) end++;
      const symbol = ir.slice(at, end as i64);
      if (!called.has(symbol)) {
        const start = ir.lastIndexOf("\n", at) + 1;
        let close = ir.indexOf("\n", at);
        if (close < 0) close = ir.length as i64;
        const line = ir.slice(start, close);
        const calls = /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?$/.test(
          ir.slice(start, at),
        );
        if (!line.startsWith(";") && (calls || !named.has(symbol))) {
          // One line can name hundreds, as a C source held in a constant does.
          if (out.length === 0 || out[out.length - 1]! !== line) out.push(line);
          named.add(symbol);
        }
        if (calls) called.add(symbol);
      }
      at = ir.indexOf(prefix, end as i64);
    }
  }
  return out;
}

const wordCode = (c: u16) =>
  c === 95 ||
  (c >= 48 && c <= 57) ||
  (c >= 65 && c <= 90) ||
  (c >= 97 && c <= 122);

// The session a check's tables hold, the rest of what was kept dropped as this returns.
function sessionOf(kept: Kept): Session {
  let { checked } = kept;
  let { tables } = checked;
  return tables.session;
}

// `built` for `fishc watch`, from what its last build kept: a program whose files all read as they
// did is not loaded or checked again. Gives what to keep for the next build. `manifest` is the
// package's, which a build may read.
/** @throws {CompileError | Error | IoError | JsonError} */
export function builtKept(
  session: BuildSession,
  file: string,
  out: string,
  release: boolean,
  panic: Panic,
  links: string[],
  target: Target,
  leaks: boolean,
  debug: boolean,
  looked: Mut<string[]>,
  kept: Kept | undefined,
  manifest: string | undefined,
  keep = true,
  profile: Profiling = false,
  hotPatch = false,
): {
  ir: string[];
  warnings: CompileError[];
  session: BuildSession;
  kept: Kept;
} {
  let { core, caches } = apart(session);
  core.build = buildFor(core.build, target.triple, release);
  let made = compiledKept(
    core,
    file,
    release,
    panic,
    leaks,
    debug,
    looked,
    kept,
    manifest,
    keep,
    profile,
    hotPatch,
  );
  const instrumenting = stageStart(made.kept.checked.tables.session);
  const ir = instrumentedPieces(made.ir, target);
  const shim = rustShim(made.kept.loaded.rust, made.kept.checked);
  if (shim !== undefined) refuseForeignRust(target);
  stageEnd(made.kept.checked.tables.session, "instrument", instrumenting);
  const splitting = stageStart(made.kept.checked.tables.session);
  const split = parts(
    ir,
    partSymbols(ir, made.kept.checked, release, debug),
    release,
    target,
    debug,
    made.defines,
  );
  const names = namesTable(made.kept.checked, made.helpers);
  stageEnd(made.kept.checked.tables.session, "split", splitting);
  if (made.kept.checked.tables.session.timings !== undefined)
    for (const [name, ms] of split.times)
      made.kept.checked.tables.session.timings!.ms.set(name, ms);
  let {
    checked,
    parts: checkerParts,
    loaded,
    contents,
    carried,
    emitted,
    units,
  } = made.kept;
  let { instances, tables, warnings } = checked;
  let building = together(tables.session, caches);
  // The next build gives the kept tables its own session.
  tables.session = scriptedSession();
  let known = new Map<string, string[]>();
  if (units !== undefined) known = units;
  const natives = nativesOf(
    chosenBy(runtimeMarks(ir), split),
    release,
    target,
    leaks,
    profile,
    building.runtimeUnits ?? [],
  );
  linked(
    building,
    natives,
    split,
    out,
    release,
    packageLinks(loaded.fish, links),
    shim,
    target,
    leaks,
    debug,
    known,
  );
  writeFileSync(`${out}.fshnames`, names);
  return {
    ir,
    warnings: made.warnings,
    session: building,
    kept: {
      checked: { instances, tables, warnings },
      parts: checkerParts,
      loaded,
      contents,
      carried,
      emitted,
      units: known,
    },
  };
}

// `compile` for `fishc watch`, from what its last build kept, giving the IR, the warnings and what
// to keep.
/** @throws {CompileError | Error | IoError | JsonError} */
export function compiledKept(
  session: Session,
  file: string,
  release: boolean,
  panic: Panic,
  leaks: boolean,
  debug: boolean,
  looked: Mut<string[]>,
  kept: Kept | undefined,
  manifest: string | undefined,
  keep = true,
  profile: Profiling = false,
  hotPatch = false,
): {
  ir: string[];
  warnings: CompileError[];
  kept: Kept;
  helpers: Map<string, string>;
  defines: Functions;
} {
  const reusing = kept !== undefined;
  // Reading the files again and putting the changed ones back, apart from the check it times itself.
  // Counted by hand from the front end's stages, since the session it starts on moves into the
  // check's tables and takes its own copy of the timings with it.
  const began = performance.now();
  let before: f64 = 0;
  if (session.timings !== undefined)
    for (const name of FRONT_END) before += session.timings!.ms.get(name) ?? 0;
  let queries = new Queries(file, manifest, new Map<string, string>());
  let given = session;
  given.build = buildFor(given.build, undefined, release);
  if (!keep) given.plain = true;
  let start = queries.checked(given, looked, kept);
  if (start.checked.tables.session.timings !== undefined) {
    let after: f64 = 0;
    for (const name of FRONT_END)
      after += start.checked.tables.session.timings!.ms.get(name) ?? 0;
    start.checked.tables.session.timings!.ms.set(
      "reload",
      performance.now() - began - (after - before),
    );
  }
  return generatedKept(
    start,
    file,
    release,
    panic,
    leaks,
    debug,
    reusing,
    keep,
    profile,
    0,
    hotPatch,
  );
}

// The IR of a program checked as `compiledKept` checks one, with its warnings and what to keep.
// Once its functions' text comes to `holds`, unless that is 0, the rest are in the file of `defines`
// and the IR has only their first lines.
/** @throws {CompileError | Error | IoError | JsonError} */
function generatedKept(
  start: Kept,
  file: string,
  release: boolean,
  panic: Panic,
  leaks: boolean,
  debug: boolean,
  reusing: boolean,
  keep: boolean,
  profile: Profiling,
  holds: usize = 0,
  hotPatch: boolean = false,
  sampleProfile: boolean = false,
  fnReach: boolean = false,
): {
  ir: string[];
  warnings: CompileError[];
  kept: Kept;
  helpers: Map<string, string>;
  defines: Functions;
} {
  const failed = start.checked.tables.session.failed;
  start.checked.tables.session.failed = undefined;
  const sources = [...start.loaded.sources];
  // Debug info marks every function's lines, so a `-g` build emits every function again.
  let made = generated(start.checked, start.loaded, {
    src: readFileSync(file, "utf8"),
    file,
    release,
    panic,
    library: false,
    sources,
    leaks,
    profile,
    debug,
    sampleProfile,
    failed,
    prior: debug || sampleProfile ? undefined : start.emitted,
    rechecked: start.rechecked,
    keep,
    records: true,
    holds,
    hotPatch,
    fnReach,
  });
  let warnings = [...made.checked.warnings];
  // A clean check gives its warnings in the order they are written in, which a kept one's
  // positions only give through their files' maps.
  if (reusing) {
    const placed: Ref<Source[]> = made.loaded.sources;
    warnings.sort(
      (a, b) =>
        (realOffset(a.start, placed) as i64) -
        (realOffset(b.start, placed) as i64),
    );
  }
  return {
    ir: made.ir,
    warnings,
    kept: {
      checked: made.checked,
      parts: start.parts,
      loaded: made.loaded,
      contents: start.contents,
      carried: start.carried,
      emitted: made.emitted,
      units: start.units,
    },
    helpers: made.helpers,
    defines: made.defines,
  };
}

// How a build from what `fishc watch` kept differs from a clean build of `file`: its IR, its
// warnings, or the error it stopped at, or undefined when they match.
/** @throws {IoError} */
export function cleanDifference(
  session: Session,
  file: string,
  release: boolean,
  panic: Panic,
  leaks: boolean,
  debug: boolean,
  got: Ref<{ ir: string; warnings: CompileError[] } | CompileError>,
  profile: Profiling = false,
): string | undefined {
  let clean:
    { ir: string; warnings: CompileError[] } | CompileError | undefined;
  try {
    let looked: string[] = [];
    const made = compiledIn(
      newCompilation(session),
      readFileSync(file, "utf8"),
      file,
      release,
      panic,
      false,
      leaks,
      debug,
      looked,
      profile,
    );
    clean = { ir: made.ir.join("\n"), warnings: [...made.checked.warnings] };
  } catch (e) {
    if (!(e instanceof CompileError))
      return `the clean build failed: ${(e as { message: string }).message}`;
    clean = e;
  }
  const want = clean!;
  if (want instanceof CompileError || got instanceof CompileError) {
    const wanted =
      want instanceof CompileError ? `error ${shownError(want)}` : "a build";
    const gave =
      got instanceof CompileError ? `error ${shownError(got)}` : "a build";
    return wanted === gave
      ? undefined
      : `a clean build gives ${wanted}, the kept one ${gave}`;
  }
  const ir = irDifference(want.ir, got.ir);
  // In one order, as a clean check gives what it finds before checking last and a kept one
  // sorts them all.
  const wantWarnings = want.warnings.map(shownError).toSorted().join("\n");
  const gotWarnings = got.warnings.map(shownError).toSorted().join("\n");
  if (wantWarnings === gotWarnings) return ir;
  const said = `the warnings differ:\n--- clean\n${wantWarnings}\n--- kept\n${gotWarnings}`;
  return ir === undefined ? said : `${ir}\n${said}`;
}

// How a kept build's IR differs from a clean build's, `want`, or undefined when they match but
// for the names their code gives them.
function irDifference(want: string, got: string): string | undefined {
  if (want === got) return undefined;
  if (namedByCode(want).join("\n") === namedByCode(got).join("\n"))
    return undefined;
  const named = functionDifference(want, got);
  if (named !== undefined) return named;
  // Told where the texts part, by the first piece one has that the other lacks.
  const wantSet = irPieces(want);
  const gotSet = irPieces(got);
  if (wantSet.join("\n") === gotSet.join("\n"))
    return `the IR has the same functions and globals as a clean build's, in another order, first apart at line ${firstDifference(want, got)}`;
  const missing =
    wantSet.find((p) => !gotSet.includes(p)) ??
    gotSet.find((p) => !wantSet.includes(p)) ??
    "";
  const lines = missing.split("\n");
  return `the IR differs from a clean build's, first at piece ${firstDifference(wantSet.join("\n"), gotSet.join("\n"))}: ${lines.length > 0 ? lines[0]! : ""}`;
}

// The first function, in a clean build's order, whose IR differs from the kept build's, with the
// first line where the two part; or one only the kept build defines.
function functionDifference(clean: string, kept: string): string | undefined {
  const want = definesIn(clean.split("\n"));
  const got = definesIn(kept.split("\n"));
  for (const [name, body] of want) {
    const had = got.get(name);
    if (had === undefined)
      return `the IR differs from a clean build's, first in function ${name}, which the kept build leaves out`;
    if (had !== body) {
      const at = firstDifference(body, had!);
      const wanted = body.split("\n");
      const gave = had!.split("\n");
      return `the IR differs from a clean build's, first in function ${name}, at its line ${at}:\n- clean: ${at <= wanted.length ? wanted[at - 1]! : "(ended)"}\n+ kept:  ${at <= gave.length ? gave[at - 1]! : "(ended)"}`;
    }
  }
  for (const name of got.keys())
    if (!want.has(name))
      return `the IR differs from a clean build's, first in function ${name}, which only the kept build defines`;
  return undefined;
}

// Drops unreferenced internal definitions and private/internal globals so a kept build that
// omits dead generated methods or closures still matches a clean build.
function reachablePieces(pieces: Ref<string[]>): string[] {
  let byName = new Map<string, string>();
  let roots: string[] = [];
  for (const piece of pieces) {
    const name = itemName(piece);
    if (
      name !== undefined &&
      (piece.startsWith("define ") || piece.startsWith("@"))
    )
      byName.set(name, piece);
    if (piece.startsWith("define ") && !piece.startsWith("define internal "))
      roots.push(piece);
  }
  if (roots.length === 0) return [...pieces];
  let live = new Set<string>();
  let queue: string[] = [];
  for (const root of roots) {
    const name = itemName(root);
    if (name !== undefined && !live.has(name)) {
      live.add(name);
      queue.push(root);
    }
  }
  while (queue.length > 0) {
    const text = queue.pop()!;
    for (const m of text.matchAll(/@(?:"(?:[^"\\]|\\.)*"|[\w.$-]+)/g)) {
      const ref = m[0]!;
      if (live.has(ref)) continue;
      const target = byName.get(ref);
      if (target === undefined) continue;
      live.add(ref);
      queue.push(target);
    }
  }
  let kept: string[] = [];
  for (const piece of pieces) {
    const name = itemName(piece);
    if (
      name !== undefined &&
      piece.startsWith("define internal ") &&
      !live.has(name)
    )
      continue;
    if (
      name !== undefined &&
      piece.startsWith("@") &&
      (piece.includes(" = private ") || piece.includes(" = internal ")) &&
      !live.has(name)
    )
      continue;
    kept.push(piece);
  }
  return kept;
}

// The IR's pieces, sorted, with each instance named by its code. Instances of one function given
// closures shaped alike are numbered in the order they were checked, which an edit changes, so two
// builds may give the same functions each other's numbers; what is made for one, an instance or a
// helper, is named by a hash of a description holding that number.
function namedByCode(ir: string): string[] {
  const pieces = reachablePieces(irPieces(ir));
  const plain = (name: string): string =>
    name
      .replace(/#\w+(\.\d+)?/g, "#")
      .replace(
        /^(@"?(?:fsh)?\.[\w.]*?\.)[0-9a-z]{9,13}(?:\.\d+)?(?=\.|"|:|$)/,
        "$1",
      );
  let codes = new Map<string, string>();
  for (const piece of pieces) {
    const name = itemName(piece);
    if (name !== undefined && (name.includes("#") || plain(name) !== name))
      codes.set(name, piece);
  }
  let named = new Map<string, string>();
  for (const name of codes.keys()) named.set(name, plain(name));
  // Each round tells apart the instances whose code names ones the last round told apart.
  for (let known: usize = 0; ;) {
    let next = new Map<string, string>();
    for (const [name, code] of codes)
      next.set(name, `${plain(name)}~${fullDigest(renamed(code, named))}`);
    named = next;
    const apart = new Set<string>([...named.values()]).size;
    if (apart === known) break;
    known = apart;
  }
  return pieces.map((piece) => renamed(piece, named)).toSorted();
}

// IR text with each `@` name `named` holds given as it says.
function renamed(text: string, named: Ref<Map<string, string>>): string {
  return text.replace(
    /@(?:"(?:[^"\\]|\\.)*"|[\w.$-]+)/g,
    (name) => named.get(name) ?? name,
  );
}

// The IR's top-level pieces, each function whole and each other line on its own, sorted.
function irPieces(ir: string): string[] {
  let out: string[] = [];
  let open: string[] = [];
  for (const line of ir.split("\n")) {
    if (open.length > 0) {
      open.push(line);
      if (line.startsWith("}")) {
        out.push(open.join("\n"));
        open = [];
      }
    } else if (line.startsWith("define ")) open.push(line);
    else if (line !== "") out.push(line);
  }
  out.sort();
  return out;
}

// An error's code, place in the text now and message, as compared between builds.
function shownError(e: Ref<CompileError>): string {
  const start = realOffset(e.start, e.sources);
  return `${e.code} ${start}-${start + (e.end - e.start)} ${e.message}`;
}

// Where an offset a check holds is in the program's text now, through the map of the file it is
// in, when a kept check made one.
function realOffset(at: usize, sources: Ref<Source[]>): usize {
  const offset = placeOf(sources, at);
  for (let i = sources.length; i > 0; i--) {
    const s: Ref<Source> = sources[i - 1]!;
    if (offset >= s.base) return s.base + movedOffset(s, offset - s.base);
  }
  return offset;
}

// The first line, from 1, where two texts differ.
function firstDifference(a: string, b: string): usize {
  const x = a.split("\n");
  const y = b.split("\n");
  let i: usize = 0;
  while (i < x.length && i < y.length && x[i] === y[i]) i++;
  return i + 1;
}

// Cargo isn't told the target yet, so a crate would be built for the host.
/** @throws {Error} */
function refuseForeignRust(target: Ref<Target>) {
  if (target.compile.includes("-target"))
    throw new Error(
      `fishc build: Rust crates can't be built for ${target.triple} yet; build on a ${target.triple} machine, or without --target`,
    );
  if (target.sanitize === "memory")
    throw new Error(
      `fishc build: ${UNINSTRUMENTED} Rust crates; build with '--sanitize address' instead`,
    );
}

// The flags `--emit-bc` goes with: it writes LLVM 15+ bitcode for the program's IR.
const EMIT_BC_FLAGS = [
  "emit-bc",
  "out",
  "release",
  "debug",
  "deny-warnings",
  "panic",
  "locked",
  "offline",
  "flag",
  "move-workers",
];

// `fishc build --emit-bc`: compiles `file` to LLVM 15+ bitcode and writes it to `written`.
/** @throws {Error | IoError} */
function emitBcFile(
  sessionFor: () => BuildSession,
  file: string,
  written: string,
  release: boolean,
  debug: boolean,
  panic: Panic,
  denyWarnings: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  try {
    let looked: string[] = [];
    const made = compiledIn(
      newCompilation(plain(sessionFor())),
      src,
      file,
      release,
      panic,
      false,
      false,
      debug,
      looked,
      false,
    );
    for (const w of made.checked.warnings)
      console.error(painted(w, file, src, "warning"));
    if (denyWarnings && made.checked.warnings.length > 0) return 1;
    const bc = irToBitcode(made.ir.join("\n"));
    writeFileSync(written, bc);
    return 0;
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    return 1;
  }
}

// The flags `--emit-c` goes with: it emits portable C11 instead of LLVM IR, so flags
// for linking, native targets, bundles, or other emit modes do not apply.
const EMIT_C_FLAGS = [
  "emit-c",
  "out",
  "release",
  "overflow-checks",
  "deny-warnings",
  "panic",
  "locked",
  "offline",
  "flag",
  "move-workers",
];

// `fishc build --emit-c`: checks `file` and writes portable C11 to `written`. Gives the exit code.
/** @throws {Error | IoError} */
function emitCFile(
  sessionFor: () => BuildSession,
  file: string,
  written: string,
  release: boolean,
  overflowChecks: boolean,
  denyWarnings: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  try {
    let compilation = newCompilation(plain(sessionFor()));
    let looked: string[] = [];
    let made = checkedSource(compilation, file, src, false, looked);
    const sources = [...made.loaded.sources];
    const names = copyNames(made.checked.tables.names);
    let warnings = [...made.checked.warnings];
    const checkOverflow =
      made.checked.tables.session.build?.overflowChecks ?? overflowChecks;
    let mod: { c: string; warnings: CompileError[] };
    try {
      mod = emitC(made.checked, {
        src,
        file,
        sources: [...sources],
        release,
        overflowChecks: checkOverflow,
      });
    } catch (e) {
      throw sourced(e, names, sources);
    }
    for (const w of mod.warnings) warnings.push(w.clone());
    for (const w of warnings)
      console.error(painted(w, file, src, "warning"));
    if (denyWarnings && warnings.length > 0) return 1;
    writeFileSync(written, mod.c);
    return 0;
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    return 1;
  }
}

// The flags `--emit-ptx` and `--emit-spirv` go with: they compile `@kernel` functions to
// NVPTX or SPIR-V LLVM IR (and PTX assembly or SPIR-V binary when `llc` is installed).
const EMIT_GPU_FLAGS = [
  "emit-ptx",
  "emit-spirv",
  "out",
  "release",
  "deny-warnings",
  "locked",
  "offline",
  "flag",
  "move-workers",
];

// `fishc build --emit-ptx` / `--emit-spirv`: checks `file` and emits GPU kernel IR or assembly.
/** @throws {Error | IoError} */
function emitGpuFile(
  sessionFor: () => BuildSession,
  file: string,
  written: string,
  gpuTarget: GpuTarget,
  denyWarnings: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  try {
    let compilation = newCompilation(plain(sessionFor()));
    let looked: string[] = [];
    let made = checkedSource(compilation, file, src, false, looked);
    const sources = [...made.loaded.sources];
    const names = copyNames(made.checked.tables.names);
    let warnings = [...made.checked.warnings];
    let mod: { ir: string; warnings: CompileError[] };
    try {
      const emitted = emitGpuModule(made.checked, { target: gpuTarget });
      mod = { ir: emitted.ir, warnings: emitted.warnings };
    } catch (e) {
      throw sourced(e, names, sources);
    }
    for (const w of mod.warnings) warnings.push(w.clone());
    for (const w of warnings)
      console.error(painted(w, file, src, "warning"));
    if (denyWarnings && warnings.length > 0) return 1;
    if (gpuTarget === "ptx" && !written.endsWith(".ll")) {
      const compiled = compileGpuIrToPtx(mod.ir);
      if (compiled.ok) {
        writeFileSync(written, compiled.output);
        return 0;
      }
      if (compiled.tool !== "") {
        console.error(
          `fishc build: '--emit-ptx' could not compile PTX: ${compiled.error}`,
        );
        return 1;
      }
      writeFileSync(written, mod.ir);
      return 0;
    }
    if (gpuTarget === "spirv" && written.endsWith(".spv")) {
      const compiled = compileGpuIrToSpirvObj(mod.ir, written);
      if (!compiled.ok) {
        console.error(
          `fishc build: '--emit-spirv' could not compile SPIR-V binary: ${compiled.error}`,
        );
        return 1;
      }
      return 0;
    }
    writeFileSync(written, mod.ir);
    return 0;
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    return 1;
  }
}

// The flags `--emit-asm` and `--emit-obj` go with: they compile the program's IR alone, as
// `--emit-llvm` prints it, so nothing that links or instruments applies.
const EMIT_FLAGS = [
  "emit-asm",
  "emit-obj",
  "lib",
  "runtime-unit-obj",
  "out",
  "release",
  "debug",
  "panic",
  "target",
  "sysroot",
  "locked",
  "offline",
  "flag",
  "layout-seed",
  "move-workers",
];

// `fishc build --emit-asm` or `--emit-obj`: the program's IR compiled by clang for `triple`, or
// this machine, into the assembly or object file `written`. Gives the exit code.
/** @throws {Error | IoError} */
function emitFile(
  sessionFor: () => BuildSession,
  file: string,
  written: string,
  asm: boolean,
  release: boolean,
  debug: boolean,
  panic: Panic,
  triple: string | undefined,
  sysroot: string | undefined,
  library: boolean = false,
  allowRuntimeExports: boolean = false,
): i64 {
  try {
    const platform = resolveTarget(triple, sysroot);
    let looked: string[] = [];
    const made = compiledIn(
      newCompilation(plain(sessionFor())),
      readFileSync(file, "utf8"),
      file,
      release,
      panic,
      library,
      false,
      debug,
      looked,
      false,
      false,
      allowRuntimeExports,
    );
    const g: string[] = debug ? ["-g"] : [];
    clang(
      [
        platform.cc ?? "clang",
        ...platform.compile,
        asm ? "-S" : "-c",
        "-x",
        "ir",
        "-",
        "-o",
        written,
        "-funwind-tables",
        ...optimization(release, platform),
        ...g,
      ],
      made.ir.join("\n"),
    );
    for (const w of made.checked.warnings)
      console.error(painted(w, file, readFileSync(file, "utf8"), "warning"));
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(painted(e, file, readFileSync(file, "utf8")));
    else console.error((e as { message: string }).message);
    return 1;
  }
}

// Writes IR in pieces to stdout as its text, joined by newlines a megabyte or so at a time, so the
// whole text is never made at once.
function writePieces(pieces: Ref<string[]>): void {
  let batch: string[] = [];
  let length: usize = 0;
  for (let i: usize = 0; i < pieces.length; i++) {
    if (i > 0) batch.push("\n");
    batch.push(pieces[i]!);
    length += pieces[i]!.length;
    if (length < 1048576) continue;
    process.stdout.write(batch.join(""));
    batch = [];
    length = 0;
  }
  if (batch.length > 0) process.stdout.write(batch.join(""));
}

// The length of IR up to which a release build is one module. Clang optimizing a module holds
// about 40 bytes for each byte of it, 24 GB for the compiler's own 570 MB, so a larger program
// is compiled a file at a time, as a dev build is, and clang holds one file's code at once.
const RELEASE_MODULE_LENGTH: usize = 64 * 1024 * 1024;
// The most of one file's functions, or of std's or the program's own, that go to clang as one
// unit. Clang holds a unit of this much IR in well under a gigabyte, so several go to it side by
// side, and a large file is cut into enough units that the longest is a few heavy functions'
// rather than the file's.
const UNIT_LENGTH: usize = 2 * 1024 * 1024;

// A build's `.fshnames` table: each compiled instance whose symbol doesn't read as its Fish name
// alone, and each helper made for a type.
function namesTable(
  checked: Mut<Checked>,
  helpers: Ref<Map<string, string>>,
): string {
  const names = symbolNames(checked.tables.arenas, checked.tables.typing);
  // Each instance's IR symbol, its own symbol, and the arguments it was made for past those of a
  // generic class it is a member of, which its class's name already shows.
  let made: { symbol: string; own: string; args: Type[] }[] = [];
  for (const i of compiledOf(checked)) {
    const body = bodyOf(checked.tables.arenas, i);
    if (body.foreign === true || body.rust !== undefined) continue;
    let args: Type[] = [];
    for (const [k, t] of i.bindings)
      if (body.scope === undefined || !body.scope!.has(k)) args.push(t);
    // With no arguments of its own and no private name renamed, it reads alone as it is named.
    if (args.length === 0 && !i.symbol.includes("@")) continue;
    made.push({
      symbol: `fsh.${names.get(i.id) ?? shortened(i.symbol)}`,
      own: i.symbol,
      args,
    });
  }
  let out: [string, string][] = [];
  for (const m of made) {
    const shown = m.args.map((t) => checked.tables.typing.described(t));
    const own = shown.length === 0 ? "" : `<${shown.join(", ")}>`;
    // Shortened as the symbol is: an argument list as long as a structural type spells out reads as
    // its digest, which keeps the table small.
    const fish = shortened(
      m.own
        .replace(/([^.\s])#[0-9a-z]{6}(\.[0-9]+)?(?=$|\.)/, `$1${own}`)
        .replace(/(#\w+)@[^.#\s]+/g, "$1"),
    );
    if (fish !== plainName(m.symbol)) out.push([m.symbol, fish]);
  }
  // A helper's type is cut short past a line's worth, as a panic message cuts one.
  for (const [symbol, helper] of helpers)
    out.push([
      symbol,
      helperName(helper.length <= 320 ? helper : `${helper.slice(0, 320)}...`),
    ]);
  return namesText(out);
}

// A build's IR as clang is given it: a release build's as one module, so `-O2` inlines across std
// and the program, unless it is over `RELEASE_MODULE_LENGTH`, and a dev build's as the program's
// part, with std's part and each of the program's files a unit of its own that the cache keeps by
// its text, so a rebuild compiles only the files whose code changed. A `-g` build keeps its files
// in the program's part, which holds the debug metadata their functions refer to.
// `defines` is what codegen made of each function as it emitted it, which the split takes in place
// of reading the functions again, unless the IR was instrumented since. `keeping` puts each unit's text
// in the output cache's store as soon as it is made, so the units are never all held at once.
/** @throws {IoError} */
function parts(
  pieces: Ref<string[]>,
  symbols: PartSymbols,
  release: boolean,
  target: Ref<Target>,
  debug = false,
  defines: Functions = new Functions(0),
  keeping = false,
  forceSplit = false,
  external: Set<string> = new Set<string>(),
): { cached: Unit[]; program: string; times: [string, f64][] } {
  if (release && !forceSplit && lengthOf(pieces) < RELEASE_MODULE_LENGTH) {
    const joined = pieces.join("\n");
    const program = debug ? joined : foldIdenticalFunctions(joined).ir;
    return { cached: [], program, times: [] };
  }
  // The selectors that stand in for GlobalISel drop a branch on a constant and keep the block it
  // never takes, and clang 18 passes over that block's return as it writes the unwind table, so
  // the code after it unwinds as if its frame were gone. A synchronous table says nothing at a
  // return, and a panic unwinds only from calls.
  const limit = debug ? 0 : UNIT_LENGTH;
  const foldUnit = (text: string): string =>
    release && !debug ? foldIdenticalFunctions(text).ir : text;
  const halves = split(
    pieces,
    symbols.std,
    symbols.own,
    symbols.byFile,
    limit,
    instruments(target) ? new Functions(0) : defines,
    withoutGlobalIsel(release, target),
    (text) => (keeping ? keptUnit(foldUnit(text)) : foldUnit(text)),
    external,
  );
  const args = [
    ...target.compile,
    "-x",
    "ir",
    "-",
    ...optimization(release, target),
    ...thinLtoCompileFlags(release, target),
    "-funwind-tables",
  ];
  const unit = (name: string, text: string): Unit =>
    keeping
      ? { name, args: [...args], kept: text, inputs: [] }
      : { name, args: [...args], stdin: text, inputs: [] };
  let cached: Unit[] = [];
  for (let i: usize = 0; i < halves.std.length; i++)
    cached.push(unit(i === 0 ? "std" : `std-${i + 1}`, halves.std[i]!));
  for (let i: usize = 0; i < halves.rest.length; i++)
    cached.push(unit(`program-${i + 2}`, halves.rest[i]!));
  for (const [file, text] of halves.groups)
    cached.push(unit(`file-${file.replace(/[^\w.-]/g, "_")}`, text));
  return {
    cached,
    program: foldUnit(halves.program),
    times: [["split names", symbols.ms], ...halves.times],
  };
}

// The symbols of the compiled functions that go to std's part, the program's own and each of its
// files', read from the checked program so a build can drop it before the split runs.
type PartSymbols = {
  std: string[];
  own: string[];
  byFile: Map<string, string[]>;
  ms: f64;
};

function partSymbols(
  pieces: Ref<string[]>,
  checked: Ref<Checked>,
  release: boolean,
  debug = false,
  forceSplit = false,
): PartSymbols {
  if (release && !forceSplit && lengthOf(pieces) < RELEASE_MODULE_LENGTH)
    return { std: [], own: [], byFile: new Map<string, string[]>(), ms: 0 };
  const naming = performance.now();
  const arenas: Ref<Arenas> = checked.tables.arenas;
  const names = symbolNames(arenas, checked.tables.typing);
  let std: string[] = [];
  let own: string[] = [];
  let byFile = new Map<string, string[]>();
  for (const i of compiledOf(checked)) {
    const body = bodyOf(arenas, i);
    if (body.foreign === true || body.rust !== undefined) continue;
    // A function taking large values through pointers has a body under a second name, which goes
    // with it; a name no function has is never asked for.
    const symbols = [
      symbolIn(arenas, i, names),
      pointerSymbol(symbolIn(arenas, i, names)),
    ];
    if (body.start >= STD_BASE && !programMade(body.name)) {
      for (const symbol of symbols) std.push(symbol);
      continue;
    }
    for (const symbol of symbols) own.push(symbol);
    if (debug) continue;
    if (forceSplit && body.name === "main") continue;
    const file = fileAt(checked.tables.files, body.start);
    const had = byFile.get(file);
    if (had === undefined) byFile.set(file, [...symbols]);
    else {
      let list: string[] = had;
      for (const symbol of symbols) list.push(symbol);
      byFile.set(file, list);
    }
  }
  return { std, own, byFile, ms: performance.now() - naming };
}

// The runtime's units a program's IR needs and the libraries they link, read before the IR is
// dropped.
// `tls` is whether the program calls the OpenSSL half of the runtime.
type Natives = { units: Unit[]; links: string[]; tls: boolean };

/** @throws {IoError} */
function nativesOf(
  ir: Ref<string[]>,
  release: boolean,
  target: Ref<Target>,
  leaks: boolean,
  profile: Profiling,
  overrides: Ref<RuntimeUnitOverride[]>,
  sim: boolean = false,
): Natives {
  return {
    units: runtimeUnits(
      ir,
      release,
      false,
      copyTarget(target),
      leaks,
      profile,
      copyRuntimeUnitOverrides(overrides),
      sim,
    ),
    links: runtimeLinks(ir, target),
    tls: callsTls(ir),
  };
}

// Builds the program, split into `halves`, into the executable `out`.
// `known` is each unit's text and object from the build before, kept by `fishc watch`, so a unit
// whose text is the same takes its object without hashing the text again; a build that isn't
// followed by another gives none, and holds no unit's text while clang runs.
/** @throws {Error | IoError} */
function linked(
  session: Mut<BuildSession>,
  natives: Ref<Natives>,
  halves: { cached: Unit[]; program: string },
  out: string,
  release: boolean,
  links: string[],
  shim: Shim | undefined,
  target: Ref<Target>,
  leaks: boolean,
  debug: boolean,
  known: Mut<Map<string, string[]>> | undefined,
  extraObjects: string[] = [],
  collectObjects: boolean = false,
  streamPool: StreamingClangPool | undefined = undefined,
): Map<string, string> {
  let collected = new Map<string, string>();
  const started = stageStart(session);
  const none: string[] = [];
  // A split program's own part is a unit beside the others, so every unit is compiled in one batch
  // and the link compiles nothing; a `-g` build's stays in the link, which gathers its debug info.
  let { cached, program } = halves;
  const alongside = !debug && cached.length > 0;
  let objects: string[];
  if (streamPool !== undefined && alongside) {
    // Cached units (indices 0..cached.length-1) were already submitted to `streamPool` while
    // codegen ran; submit the remaining program, runtime, and math units now and wait once.
    try {
      const args = [...cached[0]!.args];
      const progUnit: Unit = {
        name: "program",
        args,
        stdin: program,
        inputs: [],
      };
      program = "";
      streamPool.submit(session, progUnit, false);
      for (const u of natives.units) streamPool.submit(session, u, false);
      for (const u of mathUnits(session, [...target.compile]))
        streamPool.submit(session, u, false);
      objects = streamPool.finish();
    } catch (e) {
      streamPool.abort();
      throw e;
    }
    if (collectObjects) {
      for (let i: usize = 0; i < cached.length; i++)
        collected.set(cached[i]!.name.clone(), objects[i]!);
    }
  } else {
    if (streamPool !== undefined) streamPool.abort();
    let units: Unit[] = [];
    if (alongside) {
      const args = [...cached[0]!.args];
      units.push({ name: "program", args, stdin: program, inputs: [] });
      program = "";
    }
    for (const u of natives.units) units.push(u.clone());
    const cachedOffset: usize = units.length;
    let cachedNames: string[] = [];
    if (collectObjects) {
      for (const u of cached) cachedNames.push(u.name.clone());
    }
    units = units.concat(cached);
    for (const u of mathUnits(session, [...target.compile]))
      units.push(u.clone());
    objects =
      alongside && nativeBuild(session, release, leaks, target)
        ? nativeObjects(session, units, known)
        : knownObjects(session, units, known);
    if (collectObjects) {
      for (let i: usize = 0; i < cachedNames.length; i++)
        collected.set(cachedNames[i]!, objects[cachedOffset + i]!);
    }
  }
  for (const o of extraObjects) objects.push(o);
  stageEnd(session, "runtime", started);
  if (session.timings !== undefined)
    session.timings.notes.set("runtime", objectsNote(session.timings));
  const g = debug ? ["-g"] : none;
  const tls = [...natives.links];
  const cc = session.cc ?? "clang";
  if (target.linker === "fish") {
    let extraFlags: string[] = [];
    for (const f of target.link) extraFlags.push(f);
    for (const f of tls) extraFlags.push(f);
    if (shim !== undefined) {
      for (const f of shim.links) extraFlags.push(f);
    }
    const sysroot = validateFishLinkerFlags(links, extraFlags, target.compile);
    const linkInputs =
      shim !== undefined ? [...objects, shim.lib] : [...objects];
    if (alongside) {
      const linking = stageStart(session);
      linkMachOFiles(linkInputs, out, { sysroot });
      stageEnd(session, "link", linking);
      return collected;
    }
    const dir = scratchDir("fishc-");
    try {
      const object = join(dir, "program.o");
      const compiling = stageStart(session);
      if (nativeBuild(session, release, leaks, target)) {
        writeFileSync(
          object,
          nativeObjectForTarget(
            new TextEncoder().encode(program),
            target.triple === "" ? undefined : target.triple,
          ),
        );
      } else {
        clang(
          [
            cc,
            ...target.compile,
            "-c",
            "-x",
            "ir",
            "-",
            "-o",
            object,
            "-funwind-tables",
            ...optimization(release, target),
            ...g,
          ],
          program,
        );
      }
      stageEnd(session, "compile", compiling);
      const linking = stageStart(session);
      linkMachOFiles([object, ...linkInputs], out, { sysroot });
      stageEnd(session, "link", linking);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
    return collected;
  }
  if (release && target.lto === "thin")
    mkdirSync(thinLtoCacheDir(), { recursive: true });
  if (alongside) {
    const linking = stageStart(session);
    clang([
      ...clangArgs(
        out,
        release,
        links,
        objects,
        shim,
        copyTarget(target),
        [],
        cc,
      ),
      ...tls,
    ]);
    stageEnd(session, "link", linking);
    return collected;
  }
  if (session.timings === undefined && !debug) {
    clang(
      [
        ...clangArgs(
          out,
          release,
          links,
          objects,
          shim,
          copyTarget(target),
          ["-x", "ir", "-"],
          cc,
        ),
        ...tls,
      ],
      program,
    );
    return collected;
  }
  // Timed, the program is compiled and linked by two clang calls, so each is measured on its own.
  // A `-g` build is too, so the object macOS's debug map names has a name of fishc's choosing.
  const dir = scratchDir("fishc-");
  try {
    const object = join(dir, "program.o");
    const compiling = stageStart(session);
    clang(
      [
        cc,
        ...target.compile,
        "-c",
        "-x",
        "ir",
        "-",
        "-o",
        object,
        "-funwind-tables",
        ...optimization(release, target),
        ...thinLtoCompileFlags(release, target),
        ...g,
      ],
      program,
    );
    stageEnd(session, "compile", compiling);
    const linking = stageStart(session);
    // On macOS the debug info stays in the object, deleted below, and the binary's debug map names
    // it: as `program.o`, so the scratch directory's name doesn't make each build differ. Clang
    // gathers the info into a .dSYM only when it compiles and links in one call, so it is gathered
    // here, from the scratch directory.
    const darwin =
      target.triple === ""
        ? process.platform === "darwin"
        : target.triple.includes("-apple-");
    const prefix: string[] = debug && darwin ? [`-Wl,-oso_prefix,${dir}/`] : [];
    clang([
      ...clangArgs(
        out,
        release,
        links,
        objects,
        shim,
        copyTarget(target),
        [object],
        cc,
      ),
      ...tls,
      ...g,
      ...prefix,
    ]);
    if (debug && darwin) clang(["dsymutil", `--oso-prepend-path=${dir}`, out]);
    else if (debug && release && elf(target)) splitDebug(out);
    stageEnd(session, "link", linking);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  return collected;
}

// Whether `target` links ELF executables: Linux's, not macOS's, Windows' or WebAssembly's.
function elf(target: Ref<Target>): boolean {
  const triple = target.triple !== "" ? target.triple : (hostTriple() ?? "");
  return (
    triple !== "" &&
    !triple.includes("-apple-") &&
    !isWasm(triple) &&
    !isWindows(triple)
  );
}

// A release `-g` build's DWARF moved out of the ELF executable `out` into `out.debug`, which the
// executable names in its .gnu_debuglink, so gdb and addr2line find it beside it, as a .dSYM is
// found on macOS; the binary shipped carries none of it.
/** @throws {Error | IoError} */
function splitDebug(out: string) {
  const tool = which("llvm-objcopy") ?? which("objcopy");
  if (tool === null)
    throw new Error(
      "fishc build: a release -g build moves its debug info into a .debug file with objcopy, which isn't on PATH; install binutils or LLVM, or build without -g",
    );
  clang([tool!, "--only-keep-debug", out, `${out}.debug`]);
  clang([tool!, "--strip-debug", `--add-gnu-debuglink=${out}.debug`, out]);
}

// The backend a dev build's IR goes to when nothing chooses: `--backend` and FISH_BACKEND choose.
// LLVM: the native backend turns units into objects about 7 times faster than clang `-O0`; the
// programs it built ran about 1.5 times slower while it kept every value on the stack, and it stays
// opt-in until the ones it builds with values in registers are measured against clang's.
const DEFAULT_BACKEND = "llvm";

// Whether a build's IR goes to the native backend: a plain dev build for this machine on macOS
// or Linux (arm64 or x86-64) when the native backend is chosen. Release builds, `-g`, sanitizers,
// `--leaks` and cross targets always go to clang.
function nativeBuild(
  session: Ref<BuildSession>,
  release: boolean,
  leaks: boolean,
  target: Ref<Target>,
): boolean {
  if ((session.backend ?? DEFAULT_BACKEND) !== "native") return false;
  if (
    release ||
    leaks ||
    target.triple !== "" ||
    target.sanitize !== undefined ||
    target.ownership === true
  )
    return false;
  return (
    (process.platform === "darwin" || process.platform === "linux") &&
    (process.arch === "arm64" || process.arch === "x64")
  );
}

// Emits a native object file for the given target triple (defaulting to the host triple).
function nativeObjectForTarget(
  src: u8[],
  triple: string | undefined,
): u8[] {
  const t = triple ?? hostTriple();
  if (t === "aarch64-apple-darwin") return objectOf(src);
  if (t === "x86_64-apple-darwin") return machoX86_64ObjectOf(src);
  if (
    t === "aarch64-unknown-linux-gnu" ||
    t === "aarch64-unknown-linux-musl"
  )
    return elfArm64ObjectOf(src);
  if (
    t === "x86_64-unknown-linux-gnu" ||
    t === "x86_64-unknown-linux-musl"
  )
    return elfX86_64ObjectOf(src);
  return refuse(`unsupported native-object target '${t ?? "unknown"}'`);
}

// The units' objects with every IR unit compiled by the native backend. Its objects and clang's
// pass arguments alike, so a unit the native backend refuses or fails on goes to clang alone, unless
// FISH_NATIVE_STRICT=1 makes that an error.
/** @throws {Error | IoError} */
function nativeObjects(
  session: Mut<BuildSession>,
  units: Ref<Unit[]>,
  known: Mut<Map<string, string[]>> | undefined,
): string[] {
  const useInMemoryMir =
    process.platform === "darwin" && process.arch === "arm64";
  let mirNames: string[] = [];
  let mirUnits: MirUnit[] = [];
  let native: Unit[] = [];
  for (const u of units) {
    if (isIr(u)) {
      const nu: Unit = {
        name: u.name,
        args: [NATIVE_UNIT],
        stdin: u.stdin,
        kept: u.kept,
        inputs: [],
      };
      if (useInMemoryMir && !existsSync(objectPath(session, nu))) {
        mirNames.push(nu.name);
        mirUnits.push(buildMirUnit(unitText(nu)));
      }
      native.push(nu);
    } else native.push(u.clone());
  }
  session.mirNames = mirNames;
  session.mirUnits = mirUnits;
  try {
    return knownObjects(session, [...native], known);
  } catch (e) {
    if (
      !(e instanceof Error) ||
      !e.message.startsWith("the native backend failed") ||
      process.env.FISH_NATIVE_STRICT === "1"
    )
      throw e;
    // Every object the native backend did make is in the cache by now; the rest go to clang.
    let mixed: Unit[] = [];
    for (let i: usize = 0; i < units.length; i++)
      mixed.push(
        isIr(units[i]!) && !existsSync(objectPath(session, native[i]!))
          ? units[i]!.clone()
          : native[i]!.clone(),
      );
    return knownObjects(session, mixed, known);
  } finally {
    session.mirNames = undefined;
    session.mirUnits = undefined;
  }
}

// Whether a unit is IR for clang.
function isIr(u: Ref<Unit>): boolean {
  for (let i: usize = 0; i + 1 < u.args.length; i++)
    if (u.args[i]! === "-x" && u.args[i + 1]! === "ir") return true;
  return false;
}

// The units' objects, in their order: for each, the one built from its text before when the text is
// the same and the object is still there, else the cache's, hashed from its text; those the cache
// lacks are compiled several at once.
/** @throws {Error | IoError} */
function knownObjects(
  session: Mut<BuildSession>,
  units: Unit[],
  known: Mut<Map<string, string[]>> | undefined,
): string[] {
  if (known === undefined) return cachedObjects(session, units);
  let objects: string[] = [];
  let fresh: Unit[] = [];
  let places: usize[] = [];
  for (let i: usize = 0; i < units.length; i++) {
    const u: Ref<Unit> = units[i]!;
    // Kept apart by backend and LTO mode, so `fishc watch` never mixes native, non-LTO and ThinLTO objects.
    const key =
      u.args.length === 1 && u.args[0]! === NATIVE_UNIT
        ? `${u.name}.native`
        : u.args.includes("-flto=thin")
          ? `${u.name}.thinlto`
          : u.name;
    const was = known.get(key);
    if (
      u.inputs.length === 0 &&
      was !== undefined &&
      was[0]! === unitText(u) &&
      existsSync(was[1]!)
    ) {
      if (session.timings !== undefined) session.timings!.objects.cached++;
      objects.push(was[1]!);
      continue;
    }
    objects.push("");
    fresh.push(u.clone());
    places.push(i);
  }
  const made = cachedObjects(session, [...fresh]);
  for (let k: usize = 0; k < fresh.length; k++) {
    objects[places[k]!] = made[k]!;
    const u: Ref<Unit> = fresh[k]!;
    known.set(
      u.args.length === 1 && u.args[0]! === NATIVE_UNIT
        ? `${u.name}.native`
        : u.args.includes("-flto=thin")
          ? `${u.name}.thinlto`
          : u.name,
      [unitText(u), made[k]!],
    );
  }
  return objects;
}

// Runs clang, or a tool beside it, throwing what it printed if it fails.
/** @throws {Error | IoError} */
function clang(args: string[], stdin?: string): void {
  const done =
    stdin === undefined
      ? spawnSync(args[0]!, args.slice(1))
      : spawnSync(args[0]!, args.slice(1), { input: stdin });
  if (done.status !== 0)
    throw new Error(`clang failed:\n${new TextDecoder().decode(done.stderr)}`);
}

// `build`, with clang run without blocking, so several builds can go at once.
/** @throws {CompileError | Error | IoError | JsonError} */
export async function buildAsync(
  session: BuildSession,
  file: string,
  out: string,
  release = false,
  panic: Panic = "unwind",
  links: string[] = [],
): Promise<CompileError[]> {
  let { core, caches } = apart(session);
  let looked: string[] = [];
  let program = newCompilation(core);
  program.session.build = buildFor(program.session.build, undefined, release);
  const failed = program.session.failed;
  program.session.failed = undefined;
  const src = readFileSync(file, "utf8");
  let checkedSrc = await checkedSourceAsync(
    program,
    file,
    src,
    false,
    looked,
  );
  const sources = [...checkedSrc.loaded.sources];
  let made = generated(checkedSrc.checked, checkedSrc.loaded, {
    src,
    file,
    release,
    panic,
    library: false,
    sources,
    leaks: false,
    profile: false,
    debug: false,
    keep: false,
    failed,
  });
  const host = hostTarget();
  const halves = parts(
    made.ir,
    partSymbols(made.ir, made.checked, release),
    release,
    host,
  );
  const shim = rustShim(made.loaded.rust, made.checked);
  const wanted = packageLinks(made.loaded.fish, links);
  let building = together(made.checked.tables.session, caches);
  // ponytail: each object in turn, as Fish can't map to promises yet; Promise.all over them once it can.
  let objects: string[] = [];
  const cc = building.cc ?? "clang";
  for (const u of runtimeUnits(
    made.ir,
    release,
    false,
    hostTarget(),
    false,
    false,
    building.runtimeUnits === undefined
      ? undefined
      : copyRuntimeUnitOverrides(building.runtimeUnits!),
  )) {
    const object = await objectAsync(u, objectPath(building, u), cc);
    objects.push(object);
  }
  for (const u of halves.cached) {
    const object = await objectAsync(u, objectPath(building, u), cc);
    objects.push(object);
  }
  const math = await mathObjectsAsync(building);
  for (const o of math) objects.push(o);
  const args = [
    ...clangArgs(
      out,
      release,
      wanted,
      objects,
      shim,
      copyTarget(host),
      ["-x", "ir", "-"],
      cc,
    ),
    ...runtimeLinks(made.ir, host),
  ];
  const compiler = spawn(args[0]!, args.slice(1), {
    stdio: ["pipe", "ignore", "pipe"],
  });
  const errors = new Response(compiler.stderr);
  const [code, stderr] = await Promise.all([
    compiler.exited,
    errors.text(),
    feedStdin(compiler, halves.program),
  ]);
  if (code !== 0) throw new Error(`clang failed:\n${stderr}`);
  return made.checked.warnings;
}

/** @throws {IoError} */
async function feedStdin(
  child: Ref<ChildProcess>,
  data: string | u8[] | null,
): Promise<void> {
  try {
    await child.stdin.end(data);
  } catch (e) {
    if ((e as IoError).code !== "EPIPE") throw e;
  }
}

// The tests a build found, in declaration order, and the outcomes of those that ran in the
// interpreter, by index.
export type BuiltTests = { tests: Test[]; ran: Map<usize, Outcome> };

// Builds the tests of `files`, `.fsh` files of the package at `dir`, into one program at `out`,
// unless they have none, and gives them. Each file is loaded through a generated entry, the
// harness, whose `main` runs one test by its index. With `interpret`, the tests whose name holds
// `wanted`, or all of them, first run in the comptime interpreter, and the program is linked only
// when one of them does what comptime code can't. With `coverage` the program is counted for
// `fishc test --coverage`, built as one module, as the counters' mapping lives in one. `target` is
// what the program is built for, the host by default. `read` gives a file's text before the disk
// does, as a mutant's is.
/** @throws {CompileError | Error | IoError | JsonError} */
export function buildTests(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  out: string,
  release = false,
  interpret = false,
  wanted: string | undefined = undefined,
  docs = false,
  coverage = false,
  debug = false,
  target: Target = hostTarget(),
  read?: (path: string) => string | undefined,
  checkUnsafe = false,
  sim = false,
  linkUnits?: string,
): BuiltTests {
  // The harness is read as the manifest's path, which every package has and no `.fsh` file is, so
  // the files' names are written from the package's directory.
  const entry = join(dir, MANIFEST);
  const src = harnessImports(dir, [...files]);
  let { core, caches } = apart(session);
  if (target.triple !== "")
    core.build = buildFor(core.build, target.triple, release);
  let compilation = newCompilation(core);
  compilation.tests = true;
  const texts = expectingTexts(files, read);
  const hasReadOverride = read !== undefined;
  const hasTextOverride = texts.size > 0;
  const given = read;
  // The lines `// fish-expect-error` comments expect errors on are checked apart, by `expectedErrors`.
  const reading = move (path: string): string | undefined =>
    texts.get(realOr(path)) ?? (given === undefined ? undefined : given(path));
  let loaded = load(compilation, entry, src, reading);
  let tests: Test[];
  let program: Stmt[] = [];
  let functions: string[];
  let ran = new Map<usize, Outcome>();
  try {
    let paths: string[] = [];
    for (const f of files) paths.push(realpathSync(f));
    tests = liftTests(compilation, loaded.modules, paths, docs);
    if (tests.length === 0) return { tests, ran };
    hideMains(compilation, loaded.modules);
    functions = testFunctions(tests, loaded.modules);
    let main = harnessMain(compilation.ids, tests, loaded.modules);
    while (main.length > 0) loaded.modules[0]!.statements.push(main.shift()!);
    program = expanded(compilation, loaded, false);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  const names = copyNames(compilation.names);
  let checked = checkedProgram(
    compilation,
    program,
    false,
    loaded.sources,
  ).checked;
  if (interpret) {
    let host = new ComptimeHost(checked.tables);
    ran = interpreted(
      host,
      checked.instances,
      tests,
      functions,
      wanted,
      {
        src,
        file: relative(process.cwd(), entry),
        names,
        sources: loaded.sources,
      },
      checkUnsafe,
    );
    if (
      tests.every(
        (t) =>
          ran.has(t.index) ||
          (wanted !== undefined && !t.name.includes(wanted)),
      )
    )
      return { tests, ran };
  }
  const sources = [...loaded.sources];
  const made = generated(checked, loaded, {
    src,
    file: entry,
    release,
    panic: "unwind",
    sources,
    harness: true,
    debug: coverage || debug,
    coverage,
  });
  const shim = rustShim(made.loaded.rust, made.checked);
  const libs = packageLinks(made.loaded.fish, []);
  if (shim !== undefined) refuseForeignRust(target);
  const envManifest = process.env.FISH_LINK_UNITS;
  const manifestPath =
    linkUnits !== undefined && linkUnits !== ""
      ? linkUnits
      : envManifest !== undefined && envManifest !== ""
        ? envManifest
        : undefined;
  const expectedCc = target.cc ?? caches.cc ?? "clang";
  const expectedRtKey =
    made.checked.tables.session.runtimeUnits === undefined
      ? ""
      : runtimeUnitCacheKey(made.checked.tables.session.runtimeUnits!);
  const loadedManifest =
    !coverage &&
    !debug &&
    !hasReadOverride &&
    !hasTextOverride &&
    manifestPath !== undefined
      ? loadUnitManifest(
          manifestPath!,
          manifestFlags(
            expectedCc,
            made.checked.tables.session.layoutSeed,
            expectedRtKey,
            made.checked.tables.session.build,
            target,
            release,
            debug,
            false,
            "unwind",
            false,
            false,
          ),
        )
      : undefined;
  let halves: { cached: Unit[]; program: string } = { cached: [], program: "" };
  let extraObjects: string[] = [];
  if (coverage) halves.program = made.ir.join("\n");
  else if (loadedManifest !== undefined) {
    const linkable = linkableExternalSymbols(loadedManifest!, made.ir);
    const useExternal = linkable.external.size > 0;
    const split = parts(
      made.ir,
      partSymbols(made.ir, made.checked, release, debug, useExternal),
      release,
      target,
      debug,
      new Functions(0),
      false,
      useExternal,
      linkable.external,
    );
    halves = { cached: split.cached, program: split.program };
    if (useExternal) {
      extraObjects = selectManifestObjects(
        loadedManifest!,
        linkable.safeUnits,
        halves.program,
        halves.cached,
      );
    }
  } else {
    const split = parts(
      made.ir,
      partSymbols(made.ir, made.checked, release, debug),
      release,
      target,
      debug,
    );
    halves = { cached: split.cached, program: split.program };
  }
  let building = together(made.checked.tables.session, caches);
  if (target.cc !== undefined) building.cc = target.cc;
  let known = new Map<string, string[]>();
  const natives = nativesOf(
    made.ir,
    release,
    target,
    false,
    false,
    building.runtimeUnits ?? [],
    sim,
  );
  linked(
    building,
    natives,
    halves,
    out,
    release,
    libs,
    shim,
    coverage ? withFlags(target, ["-fprofile-instr-generate"]) : target,
    false,
    debug,
    known,
    extraObjects,
  );
  return { tests, ran };
}

export type LiveTestImageBuild = {
  tests: Test[];
  live: boolean;
  snapshot: HotPatchSnapshot | undefined;
};

export type LiveTestPatchResult =
  | { kind: "noop"; snapshot: HotPatchSnapshot }
  | {
      kind: "patched";
      library: string;
      names: string[];
      symbols: string[];
      affected: AffectedTests;
      snapshot: HotPatchSnapshot;
    }
  | { kind: "restart"; reason: string };

function sameTestMetadata(a: Ref<Test[]>, b: Ref<Test[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    const x: Ref<Test> = a[i]!;
    const y: Ref<Test> = b[i]!;
    if (
      x.name !== y.name ||
      x.module.path !== y.module.path ||
      x.index !== y.index ||
      x.async !== y.async ||
      x.leaks !== y.leaks ||
      x.release !== y.release ||
      x.mark !== y.mark
    )
      return false;
  }
  return true;
}

function sameFileList(a: Ref<string[]>, b: Ref<string[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function hasExpectedErrorComments(files: Ref<string[]>): boolean throws IoError {
  return expectingTexts(files, undefined).size > 0;
}

function paintLiveError(e: Ref<CompileError>, dir: string): string {
  return painted(e, relative(process.cwd(), join(dir, MANIFEST)), "");
}

// Builds a hot-patchable live test image when all tests are sync on POSIX, or a standard test
// binary when ineligible (setting `live: false`).
/** @throws {CompileError | Error | IoError | JsonError} */
export function buildLiveTestImage(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  out: string,
  docs = false,
): LiveTestImageBuild {
  const entry = join(dir, MANIFEST);
  const src = harnessImports(dir, [...files]);
  let { core, caches } = apart(session);
  let compilation = newCompilation(core);
  compilation.tests = true;
  const texts = expectingTexts(files, undefined);
  const reading = move (path: string): string | undefined =>
    texts.get(realOr(path));
  let loaded = load(compilation, entry, src, reading);
  let tests: Test[];
  let program: Stmt[] = [];
  let live: boolean;
  try {
    let paths: string[] = [];
    for (const f of files) paths.push(realpathSync(f));
    tests = liftTests(compilation, loaded.modules, paths, docs);
    if (tests.length === 0)
      return { tests, live: false, snapshot: undefined };
    hideMains(compilation, loaded.modules);
    live =
      process.platform !== "win32" &&
      tests.every((t) => !t.async && t.release !== true);
    let main = live
      ? liveHarnessMain(compilation.ids, tests, loaded.modules)
      : harnessMain(compilation.ids, tests, loaded.modules);
    while (main.length > 0) loaded.modules[0]!.statements.push(main.shift()!);
    program = expanded(compilation, loaded, false);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  let checked = checkedProgram(
    compilation,
    program,
    false,
    loaded.sources,
  ).checked;
  const sources = [...loaded.sources];
  const made = generated(checked, loaded, {
    src,
    file: entry,
    release: false,
    panic: "unwind",
    sources,
    harness: true,
    debug: false,
    coverage: false,
    hotPatch: live,
  });
  const snapshot = live
    ? snapshotProgram(made.checked, made.loaded, made.ir)
    : undefined;
  const target = hostTarget();
  const shim = rustShim(made.loaded.rust, made.checked);
  const libs = packageLinks(made.loaded.fish, []);
  if (shim !== undefined) refuseForeignRust(target);
  const split = parts(
    made.ir,
    partSymbols(made.ir, made.checked, false, false),
    false,
    target,
    false,
  );
  const halves = { cached: split.cached, program: split.program };
  let building = together(made.checked.tables.session, caches);
  if (target.cc !== undefined) building.cc = target.cc;
  let known = new Map<string, string[]>();
  const natives = nativesOf(
    made.ir,
    false,
    target,
    false,
    false,
    building.runtimeUnits ?? [],
    false,
  );
  linked(
    building,
    natives,
    halves,
    out,
    false,
    libs,
    shim,
    target,
    false,
    false,
    known,
  );
  return { tests, live, snapshot };
}

// Re-checks and classifies an edit against a running live test image, compiling a patch shared
// library and selecting only affected tests when eligible, or returning `restart` otherwise.
/** @throws {CompileError | Error | IoError | JsonError} */
export function compileLiveTestPatch(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  prevTests: Ref<Test[]>,
  prevSnapshot: Ref<HotPatchSnapshot>,
  patchDir: string,
  patchSeq: usize,
  docs = false,
): LiveTestPatchResult {
  const entry = join(dir, MANIFEST);
  const src = harnessImports(dir, [...files]);
  let { core } = apart(session);
  let compilation = newCompilation(core);
  compilation.tests = true;
  const texts = expectingTexts(files, undefined);
  const reading = move (path: string): string | undefined =>
    texts.get(realOr(path));
  let loaded = load(compilation, entry, src, reading);
  let tests: Test[];
  let program: Stmt[] = [];
  try {
    let paths: string[] = [];
    for (const f of files) paths.push(realpathSync(f));
    tests = liftTests(compilation, loaded.modules, paths, docs);
    if (!sameTestMetadata(prevTests, tests))
      return { kind: "restart", reason: "test list changed" };
    if (!tests.every((t) => !t.async && t.release !== true))
      return { kind: "restart", reason: "async or release test added" };
    hideMains(compilation, loaded.modules);
    let main = liveHarnessMain(compilation.ids, tests, loaded.modules);
    while (main.length > 0) loaded.modules[0]!.statements.push(main.shift()!);
    program = expanded(compilation, loaded, false);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  let checked = checkedProgram(
    compilation,
    program,
    false,
    loaded.sources,
  ).checked;
  const sources = [...loaded.sources];
  const made = generated(checked, loaded, {
    src,
    file: entry,
    release: false,
    panic: "unwind",
    sources,
    harness: true,
    debug: false,
    coverage: false,
    keep: true,
    hotPatch: true,
  });
  const nextSnapshot = snapshotProgram(made.checked, made.loaded, made.ir);
  const decision = classifyHotPatch(prevSnapshot, nextSnapshot);
  if (decision.kind === "restart") {
    return { kind: "restart", reason: decision.reason };
  }
  if (decision.kind === "noop") {
    return { kind: "noop", snapshot: nextSnapshot };
  }
  const affected = affectedTests(
    made.checked,
    tests,
    made.loaded.modules,
    decision.symbols,
  );
  const patchIr = buildPatchIr(made.ir, decision.symbols);
  if (patchIr === undefined) {
    return { kind: "restart", reason: "changed symbol missing from IR" };
  }
  const suffix = process.platform === "darwin" ? "dylib" : "so";
  const libPath = join(
    patchDir,
    `test-patch-${Date.now()}-${patchSeq}.${suffix}`,
  );
  compilePatchLibrary(patchIr!, libPath);
  return {
    kind: "patched",
    library: libPath,
    names: decision.names,
    symbols: decision.symbols,
    affected,
    snapshot: nextSnapshot,
  };
}

// The text of each of `files` holding a `// fish-expect-error` comment, `read` giving it before the
// disk does, with the lines the comments expect errors on written as spaces, by its real path.
/** @throws {IoError} */
function expectingTexts(
  files: Ref<string[]>,
  read: Ref<((path: string) => string | undefined) | undefined>,
): Map<string, string> {
  let out = new Map<string, string>();
  for (const f of files) {
    const text =
      (read === undefined ? undefined : read(f)) ?? readFileSync(f, "utf8");
    const expected = expectedErrorsIn(text);
    if (expected.length > 0)
      out.set(realOr(f), withoutExpected(text, expected));
  }
  return out;
}

function realOr(path: string): string {
  try {
    return realpathSync(path);
  } catch (_e) {
    return path;
  }
}

// Checks each `// fish-expect-error <code>` comment of `files` by checking the tests' program with
// only its line of those the comments expect errors on: it holds when the program's first error has
// the code and is on that line. Prints each comment's verdict, unless `quiet`, and gives how many
// were checked and how many failed.
/** @throws {Error | IoError | JsonError} */
function expectedErrors(
  fresh: () => BuildSession,
  dir: string,
  files: Ref<string[]>,
  quiet: boolean,
): { checked: usize; failed: usize } {
  const texts = expectingTexts(files, undefined);
  let checked: usize = 0;
  let failed: usize = 0;
  for (const f of files) {
    const real = realOr(f);
    if (!texts.has(real)) continue;
    const text = readFileSync(f, "utf8");
    const expected = expectedErrorsIn(text);
    const shown = packageKey(dir, f);
    for (let i: usize = 0; i < expected.length; i++) {
      const e: Ref<ExpectedError> = expected[i]!;
      checked++;
      const wrong = expectationFailure(
        fresh.clone(),
        dir,
        files,
        texts,
        real,
        withoutExpected(text, expected, i),
        e,
      );
      if (wrong !== undefined) failed++;
      if (quiet) continue;
      const line = locate(text, e.line.start).line;
      const verdict = wrong === undefined ? "ok" : "FAIL";
      process.stdout.write(
        `${verdict} ${shown} > fish-expect-error ${e.code} (line ${line})\n${wrong === undefined ? "" : `${painted(wrong, shown, text)}\n`}`,
      );
    }
  }
  if (checked > 0 && !quiet)
    console.log(
      `${checked - failed} expected errors happened, ${failed} failed`,
    );
  return { checked, failed };
}

// Why the comment `e` of the file at `real`, given as `text`, fails, as an error at the comment, or
// undefined when the tests' program, `texts` giving the other files, fails with its error first.
/** @throws {Error | IoError | JsonError} */
function expectationFailure(
  fresh: () => BuildSession,
  dir: string,
  files: Ref<string[]>,
  texts: Ref<Map<string, string>>,
  real: string,
  text: string,
  e: Ref<ExpectedError>,
): CompileError | undefined {
  if (!/^E[0-9]{4}$/.test(e.code) || explain(e.code) === undefined)
    return catalogued(
      "E1122",
      "tests.expectErrorCode",
      [e.code],
      e.start,
      e.end,
    );
  let given = texts.clone();
  given.set(real, text);
  const entry = join(dir, MANIFEST);
  const src = harnessImports(dir, [...files]);
  const got = testsError(fresh(), entry, src, files, given);
  if (got === undefined)
    return catalogued(
      "E1122",
      "tests.expectErrorGone",
      [e.code],
      e.start,
      e.end,
    );
  const many = got.errors.length > 0;
  const count = many ? got.errors.length : 1;
  let first = "";
  for (let k: usize = 0; k < count; k++) {
    const one: Ref<CompileError> = many ? got.errors[k]! : got;
    const at = sourceOf(src, entry, one.start, got.sources);
    if (
      one.code === e.code &&
      sameFile(at.file, real) &&
      at.offset >= e.line.start &&
      at.offset <= e.line.end
    )
      return undefined;
    if (first === "") {
      const place = locate(at.src, at.offset);
      first = `${packageKey(dir, at.file)}:${place.line}:${place.col}: ${one.message}`;
    }
  }
  return catalogued(
    "E1122",
    "tests.expectErrorOther",
    [e.code, got.code, first],
    e.start,
    e.end,
  );
}

// The first error checking the tests' program gives, its harness `src` read as `entry` and `texts`
// giving the files it holds by real path, or undefined when it checks. Nothing is emitted.
/** @throws {Error | IoError | JsonError} */
function testsError(
  session: BuildSession,
  entry: string,
  src: string,
  files: Ref<string[]>,
  texts: Map<string, string>,
): CompileError | undefined {
  let compilation = newCompilation(apart(session).core);
  let sources: Source[] = [];
  try {
    let loaded = load(
      compilation,
      entry,
      src,
      (path: string): string | undefined => texts.get(realOr(path)),
    );
    sources = [...loaded.sources];
    let paths: string[] = [];
    for (const f of files) paths.push(realpathSync(f));
    const tests = liftTests(compilation, loaded.modules, paths, false);
    hideMains(compilation, loaded.modules);
    let main = harnessMain(compilation.ids, tests, loaded.modules);
    while (main.length > 0) loaded.modules[0]!.statements.push(main.shift()!);
    const program = expanded(compilation, loaded, false);
    checkedProgram(compilation, program, false, loaded.sources);
    return undefined;
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    return e.sources.length > 0 || sources.length === 0
      ? e
      : sourced(e, undefined, sources);
  }
}

// What an interpreted test's failure is rendered against: the harness's text and name, and the
// names and files of its compilation.
type Rendering = {
  src: string;
  file: string;
  names: Names;
  sources: Ref<Source[]>;
};

// Runs each of `tests` whose name holds `wanted`, or every one, in the comptime interpreter,
// `functions` naming the function each is linked as: one that returns passes; one that panics,
// fails an assert or throws fails with where it did; one doing what comptime code can't, such as
// I/O, has no outcome, left for its native build. With `checkUnsafe` its `unsafe` code runs with
// raw pointers checked, and a test left for its native build is named as not checked, with why.
function interpreted(
  host: Mut<ComptimeHost<Tables>>,
  instances: Ref<InstanceId[]>,
  tests: Ref<Test[]>,
  functions: Ref<string[]>,
  wanted: string | undefined,
  shown: Ref<Rendering>,
  checkUnsafe: boolean,
): Map<usize, Outcome> {
  let ids = new Map<string, InstanceId>();
  for (const id of instances)
    ids.set(host.tables.arenas.instanceOf(id).symbol, id);
  let ran = new Map<usize, Outcome>();
  for (const t of tests) {
    if (
      t.mark !== undefined ||
      (wanted !== undefined && !t.name.includes(wanted))
    )
      continue;
    // Linking keeps a test function's spelling, as no other file can write it.
    const id = ids.get(functions[t.index]!.replace(/-fsh\d+$/, ""));
    if (id === undefined) continue;
    const body = bodyOf(host.tables.arenas, host.tables.arenas.instanceOf(id));
    const site: Span = { start: body.start, end: body.end };
    const run = comptimeTest(host, id, site, checkUnsafe);
    if (run.kind === "passed") ran.set(t.index, { passed: true, output: "" });
    else if (run.kind === "refused" && checkUnsafe)
      console.error(`not checked: ${t.name} runs natively, as ${run.reason}`);
    else if (run.kind === "failed")
      ran.set(t.index, {
        passed: false,
        output: `${formatError(sourced(run.error, copyNames(shown.names), shown.sources), shown.file, shown.src, run.label)}\n`,
      });
  }
  return ran;
}

// `fishc test --mutate`: the tests of the package at `dir` that `arg` picks run once as written,
// where they must pass, then once against each mutant of the code outside them, each a fresh build.
// A mutant the tests still pass survived and is named; one that doesn't compile is only counted.
// Gives 1 when any survived.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function mutatePackage(
  fresh: () => BuildSession,
  dir: string,
  arg: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
): Promise<i64> {
  let problems: string[] = [];
  const picked = testFilesFor(fishFiles(dir, problems), arg);
  for (const message of problems)
    console.error(message.replace(/^fishc fmt/, "fishc test"));
  if (typeof picked === "string") {
    console.error(picked);
    return 1;
  }
  const files = picked.files;
  const wanted = picked.filter;
  let quiet = options.clone();
  quiet.quiet = true;
  const out = join(scratchDir("fishc-mutate-"), "tests");
  try {
    const code = await mutating(fresh, dir, out, files, wanted, release, quiet);
    rmSync(dirname(out), { recursive: true, force: true });
    return code;
  } catch (e) {
    rmSync(dirname(out), { recursive: true, force: true });
    throw e;
  }
}

// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function mutating(
  fresh: () => BuildSession,
  dir: string,
  out: string,
  files: Ref<string[]>,
  wanted: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
): Promise<i64> {
  try {
    const first = await mutantRun(
      fresh(),
      dir,
      out,
      files,
      wanted,
      release,
      options,
      undefined,
    );
    if (first < 0) {
      if (wanted === undefined) console.log("no tests found");
      else console.error(`fishc test: no test's name contains '${wanted!}'`);
      return wanted === undefined ? 0 : 1;
    }
    if (first > 1) return first;
    if (first !== 0) {
      console.error(
        "fishc test --mutate: the tests fail before anything is mutated; make 'fishc test' pass first",
      );
      return 1;
    }
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    console.error(painted(e, relative(process.cwd(), join(dir, MANIFEST)), ""));
    return 1;
  }
  let killed = 0;
  let survived = 0;
  let broken = 0;
  for (const f of files) {
    const real = realpathSync(f);
    const src = readFileSync(f, "utf8");
    const shown = relative(process.cwd(), f);
    for (const m of mutantsIn(src)) {
      const text = mutated(src, m);
      let code: i64;
      try {
        code = await mutantRun(
          fresh(),
          dir,
          out,
          files,
          wanted,
          release,
          options,
          (path: string): string | undefined =>
            sameFile(path, real) ? text : undefined,
        );
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        broken++;
        continue;
      }
      if (code > 1) return code;
      if (code !== 0) {
        killed++;
        continue;
      }
      survived++;
      const at = locate(src, m.start);
      console.log(`survived ${shown}:${at.line}:${at.col}: ${m.what}`);
    }
  }
  const tried = killed + survived;
  const score = tried === 0 ? "" : `; ${(killed * 100) / tried}% caught`;
  console.log(
    `${killed} killed, ${survived} survived${broken > 0 ? `, ${broken} didn't compile` : ""}${score}`,
  );
  return survived > 0 ? 1 : 0;
}

// Builds the tests at `out`, `read` giving a mutant's text, and runs those `wanted` picks, or all of
// them. Gives the run's exit code, 1 when a test failed, or -1 when no test was picked.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {CompileError | Error | IoError | JsonError} */
async function mutantRun(
  session: BuildSession,
  dir: string,
  out: string,
  files: Ref<string[]>,
  wanted: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
  read: ((path: string) => string | undefined) | undefined,
): Promise<i64> {
  const built = buildTests(
    session,
    dir,
    files,
    out,
    release,
    false,
    wanted,
    options.docs,
    false,
    false,
    hostTarget(),
    read,
  );
  const chosen =
    wanted === undefined
      ? built.tests.clone()
      : built.tests.filter((t) => t.name.includes(wanted));
  if (chosen.length === 0) return -1;
  stageSnapshots(snapshotsOf(out), chosen);
  let running = new Set<i32>();
  let times = new Map<string, f64>();
  let failing = new Set<usize>();
  let savedSeeds = new Map<usize, u64>();
  let failingSeeds = new Map<usize, u64>();
  const order = startOrder(dir, chosen);
  const code = await Promise.race([
    runTests(
      running,
      out,
      chosen,
      order,
      dir,
      options,
      built.ran,
      times,
      failing,
      savedSeeds,
      failingSeeds,
    ),
    signalled("SIGINT", 130),
    signalled("SIGTERM", 143),
  ]);
  stopTests(running);
  return code;
}

function sameFile(path: string, real: string): boolean {
  try {
    return realpathSync(path) === real;
  } catch (_e) {
    return false;
  }
}

// Runs the tests of the package at `dir` whose name holds `filter`, or every test of the file
// `filter` names, each in a process of its own. Gives the exit code.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function testPackage(
  fresh: () => BuildSession,
  dir: string,
  filter: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
): Promise<i64> {
  const out = join(scratchDir("fishc-test-"), "tests");
  let code: i64;
  try {
    code = await testsIn(fresh, dir, out, filter, release, options);
  } catch (e) {
    rmSync(dirname(out), { recursive: true, force: true });
    throw e;
  }
  rmSync(dirname(out), { recursive: true, force: true });
  return code;
}

// `fishc test --list`: the tests a run of the package at `dir` with `arg` and `shard` would run,
// each printed as `<file> > <name>` in run order, named from the files' parse and nothing built.
/** @throws {IoError} */
function listTests(
  dir: string,
  arg: string | undefined,
  shard: { index: usize; count: usize } | undefined,
  docs: boolean,
): i64 {
  let problems: string[] = [];
  const all = fishFiles(dir, problems);
  for (const message of problems)
    console.error(message.replace(/^fishc fmt/, "fishc test"));
  const picked = testFilesFor(all, arg);
  if (typeof picked === "string") {
    console.error(picked);
    return 1;
  }
  const files =
    shard === undefined
      ? picked.files.clone()
      : shardFiles(dir, picked.files, shard!.index, shard!.count);
  const wanted = picked.filter;
  let found = 0;
  let shown = 0;
  for (const f of files) {
    const file = relative(dir, f);
    const src = readFileSync(f, "utf8");
    let names: string[];
    try {
      names = testsListedIn(src, file, docs);
    } catch (e) {
      console.error(painted(e, relative(process.cwd(), f), src));
      return 1;
    }
    found += names.length;
    for (const name of names) {
      if (wanted !== undefined && !name.includes(wanted!)) continue;
      console.log(`${file} > ${name}`);
      shown++;
    }
  }
  if (found === 0)
    console.log(
      shard === undefined
        ? "no tests found"
        : `shard ${shard!.index}/${shard!.count} has no test files`,
    );
  else if (shown === 0) {
    console.error(`fishc test: no test's name contains '${wanted ?? ""}'`);
    return 1;
  }
  return 0;
}

// A whole number above 0 written in decimal, as `--timeout` and `--jobs` take, or undefined.
// `fishc watch --watch <path>` as `--watch-path=<path>`, since `fishc test --watch` is a switch and
// one option can't be both. Only arguments before `--` are fishc's, and the command is the first
// that isn't a flag or `-p`'s member.
function watchPaths(given: string[]): string[] {
  let command: string | undefined = undefined;
  for (let i: usize = 0; i < given.length && command === undefined; i++) {
    const a = given[i]!;
    if (a === "-p" || a === "--package") i++;
    else if (a === "--") break;
    else if (!a.startsWith("-")) command = a;
  }
  if (command !== "watch") return given;
  let out: string[] = [];
  let i: usize = 0;
  while (i < given.length) {
    const a = given[i]!;
    if (a === "--") {
      for (const rest of given.slice(i as i64)) out.push(rest);
      break;
    }
    if (a === "--watch" && i + 1 < given.length) {
      out.push(`--watch-path=${given[i + 1]!}`);
      i += 2;
      continue;
    }
    out.push(a.startsWith("--watch=") ? `--watch-path=${a.slice(8)}` : a);
    i++;
  }
  return out;
}

function wholeNumber(text: string): usize | undefined {
  if (!/^[1-9][0-9]{0,8}$/.test(text)) return undefined;
  return (Number(text) ?? 0) as usize;
}

// `testPackage`'s build and run, the build at `out`.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function testsIn(
  fresh: () => BuildSession,
  dir: string,
  out: string,
  filter: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
): Promise<i64> {
  let problems: string[] = [];
  const all = fishFiles(dir, problems);
  for (const message of problems)
    console.error(message.replace(/^fishc fmt/, "fishc test"));
  let picked = testFilesFor(all, filter);
  if (typeof picked === "string") {
    console.error(picked);
    return 1;
  }
  let runOptions = options.clone();
  if (runOptions.since !== undefined) {
    let selection: SinceSelection;
    try {
      selection = selectTestsSince(
        dir,
        picked.files,
        runOptions.since!,
        runOptions.docs,
      );
    } catch (e) {
      console.error((e as { message: string }).message);
      return 1;
    }
    if (selection.allReason !== undefined) {
      testNote(runOptions, `running all tests (${selection.allReason!})`);
    } else {
      picked = { files: selection.selected, filter: picked.filter };
      runOptions.sinceOmitted = selection.omittedTests;
      if (picked.files.length === 0) {
        const note =
          selection.omittedTests > 0
            ? `0 passed, 0 failed, ${selection.omittedTests} skipped (unchanged since ${runOptions.since!})`
            : "no tests found";
        nothingRan(runOptions, note);
        return 0;
      }
    }
  }
  if (runOptions.failed) {
    const last = readFailed(dir);
    if (last.length === 0) {
      nothingRan(runOptions, "no test failed in the last run");
      return 0;
    }
    let named = new Set<string>();
    for (const t of last) named.add(t.file);
    let files: string[] = [];
    for (const f of picked.files)
      if (named.has(packageKey(dir, f))) files.push(f);
    if (files.length > 0)
      return await testFiles(
        fresh,
        dir,
        out,
        files,
        undefined,
        release,
        runOptions,
      );
    goneFrom(dir, last);
    nothingRan(runOptions, undefined);
    return 0;
  }
  if (runOptions.shard === undefined)
    return await testFiles(
      fresh,
      dir,
      out,
      picked.files,
      picked.filter,
      release,
      runOptions,
    );
  const shard = runOptions.shard!.clone();
  const sliced = shardFiles(dir, picked.files, shard.index, shard.count);
  if (sliced.length === 0) {
    nothingRan(
      runOptions,
      `shard ${shard.index}/${shard.count} has no test files`,
    );
    return 0;
  }
  return await testFiles(
    fresh,
    dir,
    out,
    sliced,
    picked.filter,
    release,
    runOptions,
  );
}

// The slice `--shard` picks of `files`, leaving out first those that declare no test.
/** @throws {IoError} */
function shardFiles(
  dir: string,
  files: Ref<string[]>,
  index: usize,
  count: usize,
): string[] {
  const root = realpathSync(dir);
  let kept: string[] = [];
  let keys: string[] = [];
  for (const f of files) {
    const names = testNamesIn(f);
    if (names !== undefined && names.length === 0) continue;
    kept.push(f);
    keys.push(relative(root, realpathSync(f)));
  }
  return shardOf(kept, keys, index, count, readTimes(dir));
}

// Checks the `// fish-expect-error` comments of `files`, unless a name picks the tests, then builds
// the tests of `files` at `out` and runs those whose name holds `wanted`, or all of them.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function testFiles(
  fresh: () => BuildSession,
  dir: string,
  out: string,
  files: Ref<string[]>,
  wanted: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
): Promise<i64> {
  const expected =
    wanted === undefined
      ? expectedErrors(fresh.clone(), dir, files, options.quiet === true)
      : { checked: 0 as usize, failed: 0 as usize };
  const code = await testsBuilt(
    fresh,
    dir,
    out,
    files,
    wanted,
    release,
    options,
    expected.checked > 0,
  );
  return code === 0 && expected.failed > 0 ? 1 : code;
}

// Whether every file in `files` with runnable tests declares only `{ release: true }` tests, so a
// dev-mode run can build once in release mode directly instead of building both.
function onlyReleaseFiles(files: Ref<string[]>): boolean {
  let sawRelease = false;
  for (const f of files) {
    const info = testReleasesIn(f);
    if (info === undefined || info.hasDev) return false;
    if (info.hasRelease) sawRelease = true;
  }
  return sawRelease;
}

// `testFiles`' build and run; `expecting` says comments were checked, so no test is still something.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function testsBuilt(
  fresh: () => BuildSession,
  dir: string,
  out: string,
  files: Ref<string[]>,
  wanted: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
  expecting: boolean,
): Promise<i64> {
  let running = new Set<i32>();
  try {
    const effectiveRelease = release || onlyReleaseFiles(files);
    const built = buildTests(
      fresh(),
      dir,
      files,
      out,
      effectiveRelease,
      options.interpret,
      wanted,
      options.docs,
      options.coverage !== undefined,
      false,
      options.target === undefined ? hostTarget() : copyTarget(options.target!),
      undefined,
      options.checkUnsafe,
      options.sim,
      options.linkUnits,
    );
    const tests = built.tests;
    if (tests.length === 0) {
      const omitted = options.sinceOmitted ?? (0 as usize);
      const note =
        options.since !== undefined && omitted > 0
          ? `0 passed, 0 failed, ${omitted} skipped (unchanged since ${options.since!})`
          : expecting
            ? undefined
            : "no tests found";
      nothingRan(options, note);
      return 0;
    }
    let chosen =
      wanted === undefined
        ? tests.clone()
        : tests.filter((t) => t.name.includes(wanted));
    // The keys of the tests that failed last time, with `--failed`; those the build no longer has are
    // named and forgotten.
    let last = new Set<string>();
    let lastSeeds = new Map<string, u64>();
    if (options.failed) {
      let gone: TestKey[] = [];
      let have = new Set<string>();
      for (const t of tests)
        have.add(testKey(packageKey(dir, t.module.path), t.name));
      for (const t of readFailed(dir)) {
        const key = testKey(t.file, t.name);
        if (have.has(key)) {
          last.add(key);
          if (t.seed !== undefined) {
            const parsed = parseSimSeed(t.seed!);
            if (parsed !== undefined) lastSeeds.set(key, parsed!);
          }
        } else gone.push(t.clone());
      }
      if (gone.length > 0) goneFrom(dir, gone);
      chosen = chosen.filter((t) =>
        last.has(testKey(packageKey(dir, t.module.path), t.name)),
      );
      if (chosen.length === 0) {
        let none: TestKey[] = [];
        keepFailed(dir, none);
        nothingRan(options, undefined);
        return 0;
      }
    }
    if (chosen.length > 0) {
      let times = new Map<string, f64>();
      let failing = new Set<usize>();
      let savedSeeds = new Map<usize, u64>();
      let failingSeeds = new Map<usize, u64>();
      if (options.failed && !options.sim) {
        for (const t of chosen) {
          const seed = lastSeeds.get(
            testKey(packageKey(dir, t.module.path), t.name),
          );
          if (seed !== undefined) savedSeeds.set(t.index, seed!);
        }
      }
      stageSnapshots(snapshotsOf(out), chosen);
      let releaseRuns: ReleaseRuns | undefined = undefined;
      if (!effectiveRelease) {
        const part = partitionReleaseTests(chosen, false);
        if (part.releaseFiles.length > 0) {
          const releaseOut = `${out}-release`;
          const relBuilt = buildTests(
            fresh(),
            dir,
            part.releaseFiles,
            releaseOut,
            true,
            false,
            wanted,
            options.docs,
            options.coverage !== undefined,
            false,
            options.target === undefined
              ? hostTarget()
              : copyTarget(options.target!),
            undefined,
            options.checkUnsafe,
            options.sim,
            options.linkUnits,
          );
          let indices = new Map<usize, usize>();
          for (const t of chosen) {
            if (t.release !== true || t.mark !== undefined) continue;
            const match = relBuilt.tests.find(
              (r) => r.module.path === t.module.path && r.name === t.name,
            );
            if (match !== undefined) indices.set(t.index, match.index);
          }
          releaseRuns = { binary: releaseOut, indices };
        }
      }
      const order = startOrder(dir, chosen);
      const code = await Promise.race([
        runTests(
          running,
          out,
          chosen,
          order,
          dir,
          options,
          built.ran,
          times,
          failing,
          savedSeeds,
          failingSeeds,
          releaseRuns,
        ),
        signalled("SIGINT", 130),
        signalled("SIGTERM", 143),
      ]);
      // Interrupted, the tests still running and what they started end.
      stopTests(running);
      if (code < 2) {
        let skipped: string[] = [];
        const snapResult = saveSnapshots(
          snapshotsOf(out),
          chosen,
          failing,
          options.update,
          skipped,
        );
        const saved = savedLine(snapResult);
        if (saved !== undefined) testNote(options, saved!);
        for (const line of skippedInlineLines(skipped)) testNote(options, line);
      }
      // A run that bailed knows only of the tests that failed, so the rest of the list is kept.
      if (code < 2)
        keepFailed(
          dir,
          options.bail && code === 1
            ? failedAfter(
                dir,
                chosen.filter((t) => failing.has(t.index)),
                failing,
                failingSeeds,
                false,
              )
            : failedAfter(dir, chosen, failing, failingSeeds, options.failed),
        );
      if (code < 2) keepCompiler(dir, compilerDigest());
      // Only a whole native run of each file says how long the file takes. A shard's run writes its
      // own sidecar file so sibling shards reading this cache still slice the files identically,
      // and CI can merge the shard timings into the cache between runs.
      if (
        code < 2 &&
        !(options.bail && code === 1) &&
        wanted === undefined &&
        options.since === undefined &&
        !options.interpret &&
        !options.sim &&
        savedSeeds.size === 0
      ) {
        const rel = relativeTimes(dir, times);
        if (options.shard === undefined) keepTimes(dir, rel);
        else
          keepShardTimes(dir, options.shard!.index, options.shard!.count, rel);
      }
      if (options.coverage === undefined || code > 1) return code;
      try {
        const result = coverageReport(
          out,
          profilesOf(out),
          dir,
          options.coverage!,
          options.coverageMin,
          options.coverageSince,
        );
        process.stdout.write(result.text);
        if (result.failed !== undefined) {
          console.error(result.failed!);
          return 1;
        }
      } catch (e) {
        console.error((e as { message: string }).message);
        return 1;
      }
      return code;
    }
    console.error(`fishc test: no test's name contains '${wanted ?? ""}'`);
    return 1;
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    // The harness's own text is generated, and an error in it would be the compiler's.
    const path = relative(process.cwd(), join(dir, MANIFEST));
    if (options.reporter === "github") {
      const annotations = githubAnnotations(e, path, "");
      console.error(annotations);
      writeGithubStepSummary(githubCompileSummary(annotations));
    } else {
      console.error(painted(e, path, ""));
    }
    return 1;
  }
}

// The order to start `chosen` in: the slowest files of the package's last full run first.
function startOrder(dir: string, chosen: Ref<Test[]>): usize[] {
  let keys: string[] = [];
  for (const t of chosen) keys.push(packageKey(dir, t.module.path));
  return slowestFirst(keys, readTimes(dir));
}

// A note on the test run: on stdout, or on stderr when stdout carries a `--reporter` report.
function testNote(options: Ref<RunOptions>, text: string) {
  if (options.reporter === undefined) console.log(text);
  else console.error(text);
}

// A run that ran no test, with `note` saying why: a reporter's stdout still gets its empty report.
function nothingRan(options: Ref<RunOptions>, note: string | undefined) {
  if (note !== undefined) testNote(options, note!);
  if (options.reporter !== undefined) {
    process.stdout.write(testReport(options.reporter!, [], 0));
    if (options.reporter === "github")
      writeGithubStepSummary(githubStepSummary([], 0));
  }
}

// `times` keyed by each file's path relative to the package at `dir`.
function relativeTimes(
  dir: string,
  times: Ref<Map<string, f64>>,
): Map<string, f64> {
  let out = new Map<string, f64>();
  for (const [path, ms] of times) out.set(packageKey(dir, path), ms);
  return out;
}

// A file's path relative to the package at `dir`, as the test cache names it.
function packageKey(dir: string, path: string): string {
  try {
    return relative(realpathSync(dir), realpathSync(path));
  } catch (_e) {
    return relative(dir, path);
  }
}

function testKey(file: string, name: string): string {
  return `${file} > ${name}`;
}

// Names each of `gone`, tests that failed last time and are no longer in the package, and drops
// them from the cache.
function goneFrom(dir: string, gone: Ref<TestKey[]>) {
  for (const t of gone)
    console.error(
      `fishc test: '${t.file} > ${t.name}' failed in the last run and no longer exists`,
    );
  let dropped = new Set<string>();
  for (const t of gone) dropped.add(testKey(t.file, t.name));
  let kept: TestKey[] = [];
  for (const t of readFailed(dir))
    if (!dropped.has(testKey(t.file, t.name))) kept.push(t.clone());
  keepFailed(dir, kept);
}

// The tests failing once `ran` has run, `failing` holding the index of each that failed: those that
// failed now, then, unless the run was `--failed`'s, which ran all of them, those that failed
// before and didn't run now.
function failedAfter(
  dir: string,
  ran: Ref<Test[]>,
  failing: Ref<Set<usize>>,
  failingSeeds: Ref<Map<usize, u64>>,
  rerun: boolean,
): TestKey[] {
  let out: TestKey[] = [];
  let seen = new Set<string>();
  for (const t of ran) {
    const file = packageKey(dir, t.module.path);
    seen.add(testKey(file, t.name));
    if (failing.has(t.index)) {
      const seed = failingSeeds.get(t.index);
      out.push(
        seed === undefined
          ? { file, name: t.name }
          : { file, name: t.name, seed: String(seed!) },
      );
    }
  }
  if (rerun) return out;
  for (const t of readFailed(dir))
    if (!seen.has(testKey(t.file, t.name))) out.push(t.clone());
  return out;
}

// `fishc test -g -o <out>`: the tests `arg` picks built at `out` with debug info and not run, each
// printed as its index and name, the index being the argument the harness runs that test by, which
// is how a debugger launches one.
/** @throws {Error | IoError | JsonError} */
function debugTests(
  session: BuildSession,
  dir: string,
  arg: string | undefined,
  out: string,
  release: boolean,
): i64 {
  let problems: string[] = [];
  const all = fishFiles(dir, problems);
  for (const message of problems)
    console.error(message.replace(/^fishc fmt/, "fishc test"));
  const picked = testFilesFor(all, arg);
  if (typeof picked === "string") {
    console.error(picked);
    return 1;
  }
  const wanted = picked.filter;
  try {
    const built = buildTests(
      session,
      dir,
      picked.files,
      resolve(out),
      release,
      false,
      wanted,
      false,
      false,
      true,
    );
    let shown = 0;
    for (const t of built.tests) {
      if (wanted !== undefined && !t.name.includes(wanted)) continue;
      console.log(`${t.index} ${t.name}`);
      shown++;
    }
    if (shown > 0) return 0;
    console.error(
      built.tests.length === 0
        ? "fishc test: no tests found"
        : `fishc test: no test's name contains '${wanted ?? ""}'`,
    );
    return 1;
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    console.error(painted(e, relative(process.cwd(), join(dir, MANIFEST)), ""));
    return 1;
  }
}

// `fishc test --watch` / `fishc test --live`: keeps a single live hot-patch test image alive
// when eligible, applying body-only edits in-process and re-running only affected tests in
// isolated forked children, and falls back cleanly to a full rebuild+relink on structural,
// signature, type, top-level state, or test-list changes.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function watchTests(
  fresh: () => BuildSession,
  dir: string,
  arg: string | undefined,
  release: boolean,
  options: Ref<RunOptions>,
): Promise<i64> {
  const s = listening();
  const note = (text: string) => console.error(`[fishc] ${text}`);
  const scratch = scratchDir("fishc-test-");
  const out = join(scratch, "tests");
  const manifest = join(dir, MANIFEST);
  let problems: string[] = [];
  const picked = testFilesFor(fishFiles(dir, problems), arg);
  for (const message of problems)
    console.error(message.replace(/^fishc fmt/, "fishc test"));
  // With no argument the package's files are found again each round, so a new one joins.
  let roots: string[];
  let wanted: string | undefined;
  if (typeof picked === "string") {
    console.error(picked);
    rmSync(scratch, { recursive: true, force: true });
    return 1;
  } else {
    roots = picked.files;
    wanted = picked.filter;
  }
  const canTryLive =
    process.platform !== "win32" &&
    !release &&
    !options.sim &&
    !options.interpret &&
    !options.checkUnsafe &&
    options.coverage === undefined &&
    options.target === undefined &&
    !options.bail &&
    options.repeat <= 1 &&
    options.shuffle === undefined &&
    options.propSeed === undefined;
  let liveProc: LiveTestProcess | undefined = undefined;
  let liveTests: Test[] = [];
  let liveSnapshot: HotPatchSnapshot | undefined = undefined;
  let liveFiles: string[] = [];
  let patchSeq: usize = 0;

  const filterIndices = (
    tests: Ref<Test[]>,
    indices: Ref<usize[]>,
    filter: string | undefined,
  ): usize[] => {
    let outIdx: usize[] = [];
    for (const idx of indices) {
      if (idx >= tests.length) continue;
      const t: Ref<Test> = tests[idx]!;
      if (t.mark !== undefined) continue;
      if (filter !== undefined && !t.name.includes(filter!)) continue;
      outIdx.push(idx);
    }
    return outIdx;
  };

  let run = [...roots];
  let kept: string[] = [];
  let firstRound = true;
  let caught: Error | IoError | JsonError | undefined = undefined;
  try {
    while (received(s) === 0) {
      // Take the snapshot before running so a save made during the run still triggers another round.
      const pre = watchTestDeps(dir, manifest, roots, kept);
      const before = snapshot(pre.files);
      kept = pre.files;
      const hasExpectedErrors = hasExpectedErrorComments(roots);
      const roundCanLive = canTryLive && !hasExpectedErrors;

      if (roundCanLive && firstRound && run.length > 0) {
        try {
          const makeSession = fresh.clone();
          const built = buildLiveTestImage(
            makeSession(),
            dir,
            run,
            out,
            options.docs,
          );
          if (
            built.live &&
            built.snapshot !== undefined &&
            liveEligible(built.tests, release, options)
          ) {
            let proc = await LiveTestProcess.start(out, dir);
            liveTests = built.tests;
            liveSnapshot = built.snapshot;
            liveFiles = [...run];
            let allIdx: usize[] = [];
            for (const t of liveTests) allIdx.push(t.index);
            const toRun = filterIndices(liveTests, allIdx, wanted);
            note(`live test image started (pid ${proc.pid()})`);
            const reply = await proc.run(
              toRun,
              options.timeout,
              snapshotsOf(out),
              options.update,
            );
            if (reply.ok && reply.results !== undefined) {
              reportLiveResults(liveTests, reply.results!, options);
              liveProc = proc;
            } else {
              note(
                `live test run failed (${reply.error ?? "unknown error"}); falling back to rebuild`,
              );
              await proc.quit();
              liveProc = undefined;
              liveSnapshot = undefined;
            }
          } else {
            if (options.live === true) {
              note("live test image ineligible for this suite; running standard watch");
            }
            await testFiles(fresh.clone(), dir, out, run, wanted, release, options);
          }
        } catch (e) {
          if (e instanceof CompileError) {
            console.error(paintLiveError(e, dir));
          } else {
            console.error(`fishc test: ${(e as { message: string }).message}`);
          }
        }
        firstRound = false;
      } else if (run.length > 0) {
        let handledLive = false;
        if (
          liveProc !== undefined &&
          (!roundCanLive || !sameFileList(liveFiles, roots))
        ) {
          note(
            roundCanLive
              ? "rebuilding live test image (test file list changed)"
              : "rebuilding tests (live image no longer eligible)",
          );
          let old = liveProc;
          liveProc = undefined;
          await old.quit();
          liveSnapshot = undefined;
        }
        if (
          roundCanLive &&
          liveProc !== undefined &&
          liveSnapshot !== undefined
        ) {
          let proc = liveProc;
          liveProc = undefined;
          try {
            patchSeq++;
            const makeSession = fresh.clone();
            const res = compileLiveTestPatch(
              makeSession(),
              dir,
              liveFiles,
              liveTests,
              liveSnapshot!,
              scratch,
              patchSeq,
              options.docs,
            );
            if (res.kind === "noop") {
              liveSnapshot = res.snapshot;
              liveProc = proc;
              note("no test changes");
              handledLive = true;
            } else if (res.kind === "patched") {
              liveSnapshot = res.snapshot;
              const toRun = filterIndices(liveTests, res.affected.indices, wanted);
              note(
                `patched ${res.names.join(", ")} (${toRun.length} of ${liveTests.length} tests affected)`,
              );
              const reply = await proc.patch(
                res.library,
                toRun,
                options.timeout,
                snapshotsOf(out),
                options.update,
              );
              if (reply.ok && (reply.patched ?? 0) > 0) {
                if (reply.results !== undefined && reply.results!.length > 0) {
                  reportLiveResults(liveTests, reply.results!, options);
                }
                liveProc = proc;
                handledLive = true;
              } else {
                note(
                  `live patch failed (${reply.error ?? "no slots patched"}); rebuilding`,
                );
                await proc.quit();
                liveSnapshot = undefined;
              }
            } else {
              note(`rebuilding live test image (${res.reason})`);
              await proc.quit();
              liveSnapshot = undefined;
            }
          } catch (e) {
            if (e instanceof CompileError) {
              console.error(paintLiveError(e, dir));
              liveProc = proc;
              handledLive = true;
            } else {
              note(
                `live patch failed (${(e as { message: string }).message}); rebuilding`,
              );
              await proc.quit();
              liveSnapshot = undefined;
            }
          }
        }
        if (!handledLive) {
          if (roundCanLive && liveProc === undefined) {
            try {
              const makeSession = fresh.clone();
              const built = buildLiveTestImage(
                makeSession(),
                dir,
                roots,
                out,
                options.docs,
              );
              if (
                built.live &&
                built.snapshot !== undefined &&
                liveEligible(built.tests, release, options)
              ) {
                let proc = await LiveTestProcess.start(out, dir);
                liveTests = built.tests;
                liveSnapshot = built.snapshot;
                liveFiles = [...roots];
                let allIdx: usize[] = [];
                for (const t of liveTests) allIdx.push(t.index);
                const toRun = filterIndices(liveTests, allIdx, wanted);
                note(`live test image restarted (pid ${proc.pid()})`);
                const reply = await proc.run(
                  toRun,
                  options.timeout,
                  snapshotsOf(out),
                  options.update,
                );
                if (reply.ok && reply.results !== undefined) {
                  reportLiveResults(liveTests, reply.results!, options);
                  liveProc = proc;
                  handledLive = true;
                } else {
                  await proc.quit();
                  liveSnapshot = undefined;
                }
              }
            } catch (e) {
              if (e instanceof CompileError) {
                console.error(paintLiveError(e, dir));
                handledLive = true;
              } else {
                console.error(`fishc test: ${(e as { message: string }).message}`);
                handledLive = true;
              }
            }
          }
          if (!handledLive) {
            try {
              await testFiles(fresh.clone(), dir, out, run, wanted, release, options);
            } catch (e) {
              console.error(`fishc test: ${(e as { message: string }).message}`);
            }
          }
        }
      }
      if (arg === undefined) {
        let again: string[] = [];
        roots = fishFiles(dir, again);
      }
      const post = watchTestDeps(dir, manifest, roots, kept);
      let contents = snapshot(post.files);
      kept = post.files;
      for (const [f, text] of before) if (contents.has(f)) contents.set(f, text);
      note("waiting for changes");
      const found = await nextChanges(contents, s);
      if (found === undefined) break;
      const edited = new Set([...found]);
      const everything = edited.has(
        existsSync(manifest) ? realpathSync(manifest) : resolve(manifest),
      );
      run = [];
      for (const root of roots) {
        if (!existsSync(root)) continue;
        const names = testNamesIn(root);
        if (names !== undefined && names.length === 0) continue;
        const preDeps = pre.closures.get(root);
        const postDeps = post.closures.get(root);
        if (
          everything ||
          (preDeps !== undefined && [...preDeps].some((f) => edited.has(f))) ||
          (postDeps !== undefined && [...postDeps].some((f) => edited.has(f))) ||
          edited.has(realpathSync(root))
        )
          run.push(root);
      }
      const shownFiles = found.map((f) => relative(process.cwd(), f)).join(", ");
      note(
        run.length === 0
          ? `${shownFiles} changed; no test file depends on it`
          : `${shownFiles} changed; running ${run.map((f) => relative(process.cwd(), f)).join(", ")}`,
      );
    }
  } catch (e) {
    caught = e;
  }
  if (liveProc !== undefined) {
    let proc = liveProc;
    await proc.quit();
  }
  rmSync(scratch, { recursive: true, force: true });
  if (caught !== undefined) throw caught!;
  return s.interrupt.aborted ? 130 : 143;
}

function watchTestDeps(
  dir: string,
  manifest: string,
  roots: Ref<string[]>,
  kept: Ref<string[]>,
): { closures: Map<string, Set<string>>; files: string[] } throws IoError {
  // A manifest that doesn't read leaves out the aliases; the run after its next change says why.
  let aliases: PathAlias[] = [];
  try {
    const read = loadManifest(manifest);
    if (read.paths !== undefined) aliases = read.paths!.clone();
  } catch (_e) {}
  const existing = roots.filter((r) => existsSync(r));
  const closures = dependencies(
    existing,
    existsSync(dir) ? realpathSync(dir) : dir,
    aliases,
  );
  let watched: string[] = [manifest];
  for (const f of kept) watched.push(f);
  for (const [_root, files] of closures) for (const f of files) watched.push(f);
  return { closures, files: watchedFiles(watched) };
}

// `fishc watch --check`: checks the program whose entry is `entry`, then, each time a file the
// check read changes, checks it again from what the last check kept, so an edit to one body
// rechecks that body, printing the warnings and the error or that it checks cleanly, until SIGINT
// or SIGTERM, giving the exit code. Nothing is generated, built or run. Each check takes a session
// of its own from `fresh`, since a check uses up the one it is given.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {IoError} */
async function watchCheck(
  fresh: () => BuildSession,
  entry: string,
  manifest: string | undefined,
): Promise<i64> {
  const s = listening();
  const note = (text: string) => console.error(`[fishc] ${text}`);
  let files = watchedFiles([entry], manifest);
  let kept: Kept | undefined = undefined;
  while (received(s) === 0) {
    // Read before checking, so a save during the check still differs afterwards.
    const before = snapshot(files);
    let looked: string[] = [];
    let summary = "waiting for changes";
    let clean = false;
    try {
      const start = performance.now();
      const reusing = kept !== undefined;
      let queries = new Queries(entry, manifest, new Map<string, string>());
      let made = queries.checked(fresh(), looked, kept);
      reportTimings(
        made.checked.tables.session,
        [...FRONT_END, "reload compare", "reload read", "reload classify"],
        start,
      );
      let warnings = [...made.checked.warnings];
      if (reusing) {
        const placed: Ref<Source[]> = made.loaded.sources;
        warnings.sort(
          (a, b) =>
            (realOffset(a.start, placed) as i64) -
            (realOffset(b.start, placed) as i64),
        );
      }
      for (const w of warnings)
        console.error(painted(w, entry, textOf(entry), "warning"));
      const counted =
        warnings.length === 0
          ? ""
          : ` with ${warnings.length} warning${warnings.length === 1 ? "" : "s"}`;
      summary = `${fromHere(entry)} checks cleanly${counted}; waiting for changes`;
      clean = true;
      kept = made;
    } catch (e) {
      if (e instanceof CompileError)
        console.error(painted(e, entry, textOf(entry)));
      else console.error(`fishc: ${(e as { message: string }).message}`);
      kept = undefined;
    }
    // A check that failed may not have reached every import, so the files watched only grow then.
    let wanted: string[] = clean ? [] : [...files];
    for (const f of looked) wanted.push(f);
    wanted.push(entry);
    files = watchedFiles(wanted, manifest);
    let contents = snapshot(files);
    for (const [f, text] of before) if (contents.has(f)) contents.set(f, text);
    note(summary);
    const found = await nextChanges(contents, s);
    if (found === undefined) break;
    note(`checking: ${found.map((f) => fromHere(f)).join(", ")} changed`);
  }
  return s.interrupt.aborted ? 130 : 143;
}

// Which of the package's files `all` a run builds, and the name filter left for its tests: the one
// file `arg` names, every test of it run; or, with `arg` a filter, the files a test whose name
// holds it may be in, a file that doesn't parse kept for its build to report; or why none is.
/** @throws {IoError} */
function testFilesFor(
  all: string[],
  arg: string | undefined,
): { files: string[]; filter: string | undefined } | string {
  if (arg === undefined) return { files: all, filter: undefined };
  if (existsSync(arg) && statSync(arg).isFile()) {
    const named = realpathSync(arg);
    for (const f of all) {
      if (realpathSync(f) !== named) continue;
      const names = testNamesIn(f);
      if (names !== undefined && names.length === 0)
        return `fishc test: '${arg}' has no tests`;
      return { files: [f], filter: undefined };
    }
    return `fishc test: '${arg}' isn't one of this package's files`;
  }
  const filter: string = arg;
  let files: string[] = [];
  for (const f of all) {
    const names = testNamesIn(f);
    if (names === undefined || names.some((n) => n.includes(filter)))
      files.push(f);
  }
  if (files.length === 0)
    return `fishc test: no test's name contains '${filter}'`;
  return { files, filter };
}

// The exit code a shell gives for `signal`, once it arrives.
function signalled(signal: "SIGINT" | "SIGTERM", code: i64): Promise<i64> {
  return new Promise<i64>((resolve) => {
    process.once(signal, () => resolve(code));
  });
}

type FuzzOptions = {
  runs?: usize;
  maxTime?: usize;
  corpus?: string;
  artifacts?: string;
  replay?: string;
  asan: boolean;
  list: boolean;
};

// Discovers all `fuzz()` blocks in `files` (relative to `dir`).
/** @throws {CompileError | Error | IoError} */
function discoverFuzz(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
): FuzzTarget[] {
  if (files.length === 0) return [];
  const realDir = realpathSync(dir);
  let paths: string[] = [];
  for (const f of files) paths.push(realpathSync(f));
  const manifest = findManifest(realDir);
  const scratchDir =
    manifest === undefined
      ? realpathSync(scratchDir("fishc-fuzz-h-"))
      : undefined;
  const harnessDir =
    manifest !== undefined ? realpathSync(dirname(manifest!)) : scratchDir!;
  const entry =
    manifest !== undefined
      ? realpathSync(manifest!)
      : join(scratchDir!, "harness.fsh");
  const src = fuzzHarnessImports(harnessDir, [...paths]);
  try {
    if (scratchDir !== undefined) writeFileSync(entry, src);
    let { core } = apart(session);
    let compilation = newCompilation(core);
    compilation.tests = true;
    let loaded = load(compilation, entry, src);
    try {
      const targets = liftFuzz(compilation, loaded.modules, paths);
      let shown: FuzzTarget[] = [];
      for (const t of targets)
        shown.push({
          name: t.name,
          module: {
            file: relative(realDir, t.module.path),
            path: t.module.path,
          },
          index: t.index,
          throws: t.throws,
        });
      return shown;
    } catch (e) {
      if (e instanceof CompileError)
        throw sourced(e, copyNames(compilation.names), loaded.sources);
      throw e;
    }
  } finally {
    if (scratchDir !== undefined)
      rmSync(scratchDir!, { recursive: true, force: true });
  }
}

// Builds one `fuzz()` target (by name) into a libFuzzer executable at `out`.
/** @throws {CompileError | Error | IoError | JsonError} */
function buildFuzzTarget(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  targetName: string,
  out: string,
  asan: boolean,
  cc: string,
): void {
  const realDir = realpathSync(dir);
  let paths: string[] = [];
  for (const f of files) paths.push(realpathSync(f));
  const manifest = findManifest(realDir);
  const scratchDir =
    manifest === undefined
      ? realpathSync(scratchDir("fishc-fuzz-h-"))
      : undefined;
  const harnessDir =
    manifest !== undefined ? realpathSync(dirname(manifest!)) : scratchDir!;
  const entry =
    manifest !== undefined
      ? realpathSync(manifest!)
      : join(scratchDir!, "harness.fsh");
  const src = fuzzHarnessImports(harnessDir, [...paths]);
  try {
    if (scratchDir !== undefined) writeFileSync(entry, src);
    let { core, caches } = apart(session);
    let compilation = newCompilation(core);
    compilation.tests = true;
    let loaded = load(compilation, entry, src);
    let program: Stmt[] = [];
    try {
      const targets = liftFuzz(compilation, loaded.modules, paths);
      const chosen = targets.find((t) => t.name === targetName);
      if (chosen === undefined)
        throw new Error(
          `fishc fuzz: internal error: target '${targetName}' disappeared`,
        );
      hideMains(compilation, loaded.modules);
      let harness = fuzzHarnessMain(compilation.ids, chosen!, loaded.modules);
      while (harness.length > 0)
        loaded.modules[0]!.statements.push(harness.shift()!);
      program = expanded(compilation, loaded, true);
    } catch (e) {
      if (e instanceof CompileError)
        throw sourced(e, copyNames(compilation.names), loaded.sources);
      throw e;
    }
    const checked = checkedProgram(
      compilation,
      program,
      runtimeNames(),
      loaded.sources,
    ).checked;
    const sources = [...loaded.sources];
    const release = !asan;
    const made = generated(checked, loaded, {
      src,
      file: entry,
      release,
      panic: "abort",
      library: true,
      fuzz: true,
      sources,
      harness: true,
      debug: false,
    });
    const shim = rustShim(made.loaded.rust, made.checked);
    const wanted = packageLinks(made.loaded.fish, []);
    const platform = fuzzerTarget(asan);
    const ir = instrumentedPieces(made.ir, platform);
    const halves = parts(
      ir,
      partSymbols(ir, made.checked, release),
      release,
      platform,
      false,
    );
    let building = together(made.checked.tables.session, caches);
    building.cc = cc;
    building.clang = undefined;
    let none = new Map<string, string[]>();
    const natives = nativesOf(
      ir,
      release,
      platform,
      false,
      false,
      building.runtimeUnits ?? [],
    );
    linked(
      building,
      natives,
      halves,
      out,
      release,
      wanted,
      shim,
      platform,
      false,
      false,
      none,
    );
  } finally {
    if (scratchDir !== undefined)
      rmSync(scratchDir!, { recursive: true, force: true });
  }
}

function isArtifactName(name: string): boolean {
  return (
    name.startsWith("crash-") ||
    name.startsWith("oom-") ||
    name.startsWith("timeout-") ||
    name.startsWith("leak-")
  );
}

// Records existing libFuzzer artifact files and their mtimes so a new crash artifact can be
// identified after an inherited-stdio run without buffering libFuzzer's output in memory.
function snapshotArtifacts(dir: string): Map<string, f64> {
  let snap = new Map<string, f64>();
  try {
    for (const name of readdirSync(dir)) {
      if (!isArtifactName(name)) continue;
      const st = statSync(join(dir, name));
      if (st.isFile()) snap.set(name, st.mtimeMs);
    }
  } catch (_e) {
    // Directory may not exist yet or be unreadable.
  }
  return snap;
}

function newestArtifact(
  dir: string,
  before: Ref<Map<string, f64>>,
): string | undefined {
  let bestPath: string | undefined = undefined;
  let bestMtime: f64 = -1;
  try {
    for (const name of readdirSync(dir)) {
      if (!isArtifactName(name)) continue;
      const full = join(dir, name);
      const st = statSync(full);
      if (!st.isFile()) continue;
      const prev = before.get(name);
      if (prev !== undefined && st.mtimeMs <= prev!) continue;
      if (st.mtimeMs >= bestMtime) {
        bestMtime = st.mtimeMs;
        bestPath = full;
      }
    }
  } catch (_e) {
    return undefined;
  }
  return bestPath;
}

// Reads at most `limit` bytes plus total file size from `path` without loading huge artifacts.
/** @throws {IoError} */
function readArtifactHead(
  path: string,
  limit: usize,
): { sample: u8[]; total: usize } {
  const total = statSync(path).size as usize;
  const take = total < limit ? total : limit;
  if (take === 0) return { sample: [], total };
  let buf = new Uint8Array(take);
  const fd = openSync(path, "r");
  let got: usize = 0;
  try {
    const n = readSync(fd, buf, 0, take as i64, 0);
    if (n > 0) got = n as usize;
  } finally {
    closeSync(fd);
  }
  return { sample: buf.slice(0, got as i64), total };
}

function buildReplayHint(
  isFile: boolean,
  fileArg: string | undefined,
  totalTargets: usize,
  targetName: string,
  artifactPath: string,
): string {
  let parts: string[] = ["fishc", "fuzz"];
  if (isFile && fileArg !== undefined) parts.push(shellQuote(fileArg));
  if (totalTargets > 1) parts.push(shellQuote(targetName));
  parts.push("--replay");
  parts.push(shellQuote(artifactPath));
  return parts.join(" ");
}

type FuzzRace = { kind: "exit"; code: i64 } | { kind: "signal"; code: i64 };

function fuzzSignalled(
  signal: "SIGINT" | "SIGTERM",
  code: i64,
): Promise<FuzzRace> {
  return new Promise<FuzzRace>((resolve) => {
    process.once(signal, () => resolve({ kind: "signal", code }));
  });
}

class FuzzChildGuard {
  group: i32;
  exited: Cell<boolean>;
  constructor(group: i32) {
    this.group = group;
    this.exited = new Cell<boolean>(false);
  }
  [Symbol.dispose](): void {
    if (this.exited.get()) return;
    try {
      process.kill(-(this.group as i64), "SIGKILL");
    } catch {
      // The process group is already gone.
    }
  }
}

// Runs one built libFuzzer binary with inherited stdio so progress streams live in O(1) memory,
// detecting any saved crash artifact and printing the formatted reproducer.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {IoError} */
async function runFuzzBinary(
  binary: string,
  scratch: string,
  target: Ref<FuzzTarget>,
  isFile: boolean,
  fileArg: string | undefined,
  totalTargets: usize,
  options: Ref<FuzzOptions>,
): Promise<i64> {
  let args: string[] = [];
  let artDir = process.cwd();
  let before = new Map<string, f64>();
  if (options.replay !== undefined) {
    args.push(`-artifact_prefix=${scratch}${sep}`);
    args.push(resolve(options.replay!));
  } else {
    if (options.runs !== undefined) args.push(`-runs=${options.runs!}`);
    if (options.maxTime !== undefined)
      args.push(`-max_total_time=${options.maxTime!}`);
    if (options.artifacts !== undefined) {
      artDir = resolve(options.artifacts!);
      mkdirSync(artDir, { recursive: true });
      args.push(`-artifact_prefix=${artDir}${sep}`);
    }
    if (options.corpus !== undefined) {
      const dir = resolve(options.corpus!);
      mkdirSync(dir, { recursive: true });
      args.push(dir);
    }
    before = snapshotArtifacts(artDir);
  }
  const child = spawn(binary, args, {
    cwd: process.cwd(),
    stdio: ["ignore", "inherit", "inherit"],
    detached: true,
  });
  using guard = new FuzzChildGuard(child.pid as i32);
  const code = await child.exited;
  guard.exited.set(true);
  if (code === 0) {
    console.log(`ok ${target.module.file} > ${target.name}`);
    return 0;
  }
  const artifact =
    options.replay !== undefined
      ? resolve(options.replay!)
      : newestArtifact(artDir, before);
  if (
    artifact !== undefined &&
    existsSync(artifact!) &&
    statSync(artifact!).isFile()
  ) {
    const shown =
      options.artifacts !== undefined || options.replay !== undefined
        ? artifact!
        : relative(process.cwd(), artifact!);
    const head = readArtifactHead(artifact!, 256);
    const replayHint = buildReplayHint(
      isFile,
      fileArg,
      totalTargets,
      target.name,
      shown,
    );
    console.error(
      `\n${formatReproducer(target, shown, head.sample, head.total, replayHint)}`,
    );
  } else {
    console.error(
      `FAIL ${target.module.file} > ${target.name} (exited with ${code})`,
    );
  }
  return 1;
}

// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function runFuzzLoop(
  dir: string,
  files: Ref<string[]>,
  chosen: Ref<FuzzTarget[]>,
  totalTargets: usize,
  scratch: string,
  cc: string,
  isFile: boolean,
  fileArg: string | undefined,
  options: Ref<FuzzOptions>,
): Promise<FuzzRace> {
  for (let i: usize = 0; i < chosen.length; i++) {
    const target: Ref<FuzzTarget> = chosen[i]!;
    const binary = join(scratch, `fuzz-${i}`);
    try {
      buildFuzzTarget(
        sessionWith(false, false, true),
        dir,
        files,
        target.name,
        binary,
        options.asan,
        cc,
      );
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), join(dir, "__fish_fuzz__.fsh")),
            "",
          ),
        );
        return { kind: "exit", code: 1 };
      }
      throw e;
    }
    const ran = await runFuzzBinary(
      binary,
      scratch,
      target,
      isFile,
      fileArg,
      totalTargets,
      options,
    );
    if (ran !== 0) return { kind: "exit", code: ran };
  }
  return { kind: "exit", code: 0 };
}

// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function runFuzz(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  filter: string | undefined,
  isFile: boolean,
  fileArg: string | undefined,
  options: Ref<FuzzOptions>,
): Promise<i64> {
  let targets: FuzzTarget[];
  try {
    targets = discoverFuzz(session, dir, files);
  } catch (e) {
    if (e instanceof CompileError) {
      console.error(
        painted(e, relative(process.cwd(), join(dir, "__fish_fuzz__.fsh")), ""),
      );
      return 1;
    }
    throw e;
  }
  if (targets.length === 0) {
    console.log("no fuzz targets found");
    return 0;
  }
  const totalTargets = targets.length;
  const chosen =
    filter === undefined
      ? targets
      : targets.filter((t) => t.name.includes(filter!));
  if (chosen.length === 0) {
    console.error(
      `fishc fuzz: no fuzz target's name contains '${filter ?? ""}'`,
    );
    return 1;
  }
  if (options.list) {
    for (const t of chosen) console.log(`${t.module.file} > ${t.name}`);
    return 0;
  }
  if (
    chosen.length > 1 &&
    options.runs === undefined &&
    options.maxTime === undefined &&
    options.replay === undefined
  ) {
    console.error(
      `fishc fuzz: found ${chosen.length} fuzz targets (${chosen.map((t) => t.name).join(", ")}); name one to fuzz, or pass --runs <n> or --max-time <sec>`,
    );
    return 2;
  }
  const cc = findFuzzerClang(options.asan);
  const scratch = scratchDir("fishc-fuzz-");
  let code: i64;
  try {
    const outcome = await Promise.race([
      runFuzzLoop(
        dir,
        files,
        chosen,
        totalTargets,
        scratch,
        cc,
        isFile,
        fileArg,
        options,
      ),
      fuzzSignalled("SIGINT", 130),
      fuzzSignalled("SIGTERM", 143),
    ]);
    code = outcome.code;
  } catch (e) {
    rmSync(scratch, { recursive: true, force: true });
    throw e;
  }
  rmSync(scratch, { recursive: true, force: true });
  return code;
}

// Builds the benchmarks of `files`, `.fsh` files under `dir`, optimized as a release build is, into
// one program at `out` and gives them, each named by its file relative to `dir`. With `list`, or
// with no benchmarks, nothing is built. The harness is read as the package's manifest, or for a file
// outside any package as a file of its own in a scratch directory, as `fishc fuzz` reads its own.
/** @throws {CompileError | Error | IoError | JsonError} */
function buildBenches(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  out: string,
  list: boolean,
  release: boolean,
): Bench[] {
  const realDir = realpathSync(dir);
  let paths: string[] = [];
  for (const f of files) paths.push(realpathSync(f));
  const manifest = findManifest(realDir);
  const scratchDir =
    manifest === undefined
      ? realpathSync(scratchDir("fishc-bench-h-"))
      : undefined;
  const harnessDir =
    manifest !== undefined ? realpathSync(dirname(manifest!)) : scratchDir!;
  const entry =
    manifest !== undefined
      ? realpathSync(manifest!)
      : join(scratchDir!, "harness.fsh");
  const src = harnessImports(harnessDir, [...paths]);
  try {
    if (scratchDir !== undefined) writeFileSync(entry, src);
    let { core, caches } = apart(session);
    let compilation = newCompilation(core);
    let loaded = load(compilation, entry, src);
    let benches: Bench[] = [];
    let program: Stmt[] = [];
    try {
      const lifted = liftBenches(compilation, loaded.modules, paths);
      for (const b of lifted)
        benches.push({
          name: b.name,
          module: {
            file: relative(realDir, b.module.path),
            path: b.module.path,
          },
          index: b.index,
        });
      if (benches.length === 0 || list) return benches;
      hideMains(compilation, loaded.modules);
      let main = benchHarnessMain(compilation.ids, benches, loaded.modules);
      while (main.length > 0) loaded.modules[0]!.statements.push(main.shift()!);
      program = expanded(compilation, loaded, false);
    } catch (e) {
      if (e instanceof CompileError)
        throw sourced(e, copyNames(compilation.names), loaded.sources);
      throw e;
    }
    const checked = checkedProgram(
      compilation,
      program,
      false,
      loaded.sources,
    ).checked;
    const sources = [...loaded.sources];
    const made = generated(checked, loaded, {
      src,
      file: entry,
      release,
      panic: "abort",
      sources,
      harness: true,
      debug: !release,
    });
    const shim = rustShim(made.loaded.rust, made.checked);
    const wanted = packageLinks(made.loaded.fish, []);
    const host = hostTarget();
    const split = parts(
      made.ir,
      partSymbols(made.ir, made.checked, release, false),
      release,
      host,
      false,
    );
    let building = together(made.checked.tables.session, caches);
    let known = new Map<string, string[]>();
    const natives = nativesOf(
      made.ir,
      release,
      host,
      false,
      false,
      building.runtimeUnits ?? [],
    );
    linked(
      building,
      natives,
      { cached: split.cached, program: split.program },
      out,
      release,
      wanted,
      shim,
      host,
      false,
      !release,
      known,
    );
    return benches;
  } finally {
    if (scratchDir !== undefined)
      rmSync(scratchDir!, { recursive: true, force: true });
  }
}

// Runs the benchmarks of `files` whose name holds `filter`, or all of them, one after another in one
// build, each printing its statistics; with `list`, only names them. Supports saving baselines,
// comparing against a saved baseline (refusing machine or build-mode mismatches), and failing CI
// when any benchmark regresses beyond noise by more than `failAbove`%. Gives the exit code.
/** @throws {Error | IoError | JsonError} */
function runBenches(
  session: BuildSession,
  dir: string,
  files: Ref<string[]>,
  options: {
    filter: string | undefined;
    list: boolean;
    debug: boolean;
    save: string | undefined;
    compare: string | undefined;
    failAbove: f64 | undefined;
  },
): i64 {
  const release = !options.debug;
  const buildMode: BenchBuildMode = release ? "release" : "debug";
  const env = currentBenchEnvironment(buildMode);

  let saveName: string | undefined = undefined;
  if (options.save !== undefined) saveName = resolveBaselineName(options.save);

  let baseline: SavedBenchBaseline | undefined = undefined;
  if (options.compare !== undefined) {
    const compareName = resolveBaselineName(options.compare);
    const loadedBaseline = loadBenchBaseline(dir, compareName);
    checkEnvironmentMatch(loadedBaseline.env, env, compareName);
    baseline = loadedBaseline;
  }

  const scratch = scratchDir("fishc-bench-");
  try {
    const binary = join(scratch, "benches");
    let benches: Bench[];
    try {
      benches = buildBenches(
        session,
        dir,
        files,
        binary,
        options.list,
        release,
      );
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), join(dir, "__fish_bench__.fsh")),
            "",
          ),
        );
        return 1;
      }
      throw e;
    }
    if (benches.length === 0) {
      console.log("no benchmarks found");
      return 0;
    }
    const chosen =
      options.filter === undefined
        ? benches
        : benches.filter((b) => b.name.includes(options.filter!));
    if (chosen.length === 0) {
      console.error(
        `fishc bench: no benchmark's name contains '${options.filter ?? ""}'`,
      );
      return 1;
    }
    if (options.list) {
      for (const b of chosen) console.log(`${b.module.file} > ${b.name}`);
      return 0;
    }
    const indices = chosen.map((b) => String(b.index));
    if (saveName === undefined && baseline === undefined)
      return ranProgram(binary, indices);

    let args: string[] = ["--raw"];
    for (const idx of indices) args.push(idx);
    const ran = spawnSync(binary, args, { cwd: process.cwd() });
    const stderrText = new TextDecoder().decode(ran.stderr);
    if (stderrText !== "") console.error(stderrText.trimEnd());
    if (ran.error !== null)
      throw new Error(`failed to run benchmark harness: ${ran.error!.message}`);
    const status = ran.status ?? 1;
    if (status !== 0) return status;

    const stdoutText = new TextDecoder().decode(ran.stdout);
    const parsed = parseHarnessRecords(stdoutText);
    for (const line of parsed.passthrough) console.log(line);
    for (const rec of parsed.records) console.log(formatBenchLine(rec));

    let failedGate = false;
    if (baseline !== undefined) {
      const report = compareBenchRuns(baseline!, env, parsed.records);
      console.log(formatBenchComparison(report, options.failAbove));
      if (
        options.failAbove !== undefined &&
        exceedsFailAbove(report, options.failAbove!).length > 0
      )
        failedGate = true;
    }

    if (saveName !== undefined) {
      const savedPath = saveBenchBaseline(dir, saveName!, env, parsed.records);
      console.log(
        `saved benchmark baseline '${saveName!}' to ${relative(process.cwd(), savedPath)}`,
      );
    }

    return failedGate ? 1 : 0;
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

// The lines `fishc fmt --range <start>:<end>` formats, from 1, in the one file it names.
/** @throws {IoError} */
function rangeOf(range: string, paths: Ref<string[]>): [i64, i64] {
  const m = /^(\d+):(\d+)$/.exec(range);
  if (m === null)
    fail(
      `fishc fmt: '--range ${range}' isn't a range of lines; write it as <start>:<end>, as in '--range 3:7'`,
    );
  const first = (parseInt(m![1]!) ?? 0) as i64;
  const last = (parseInt(m![2]!) ?? 0) as i64;
  if (first < 1 || last < first)
    fail(
      `fishc fmt: '--range ${range}' covers no lines; lines count from 1 and the end comes at or after the start`,
    );
  if (paths.length !== 1)
    fail(
      "fishc fmt: '--range' formats lines of one file; name a single file, or '-' for standard input",
    );
  if (
    paths[0] !== "-" &&
    statSync(paths[0]!, { throwIfNoEntry: false })?.isDirectory() === true
  )
    fail(
      `fishc fmt: '--range' formats lines of one file, and '${paths[0]!}' is a directory`,
    );
  return [first, last];
}

// Lints the files among `paths`, a directory standing for its `.fsh` files as for `fishc fmt`, and
// a `.ts` file named itself being TS-compat: the migration rules over TS-compat files and the
// ownership rules over native ones, which must check. Each rule's hit is printed as an error is,
// then the count. A file named itself that is rc is said to have nothing to lint.
// With `fixing`, each file's auto fixes are written first, a `.ts` file moving to its `.fsh` name,
// and what is left is reported. Gives the exit code: 1 when anything is to change at a rule's
// "error" level or couldn't be read or written, else 0. A package's `[lint]` sets a rule "off",
// neither reported nor fixed in its files, or "warn", reported without failing; every other rule
// is at "error". `rules`, when given, are the only rules reported and fixed, and a `.ts`
// file moves only when A10, whose fix that is, is among them. With `json`, the hits are printed as
// one JSON object and every other line goes to stderr. With `diff`, the fixes are printed as a
// unified diff `git apply` takes, a move included, instead of written, and every other line goes to
// stderr.
// `fishc lint --ownership`: runs the TypeScript ownership and aliasing lint over plain `.ts`/`.tsx`
// files (or directories of them) without requiring Fish type-checking to succeed.
function lintOwnership(paths: Ref<string[]>, json: boolean): i64 {
  const collected = collectTsOwnershipFiles(paths);
  let code: i64 = 0;
  for (const msg of collected.problems) {
    console.error(msg);
    code = 1;
  }
  let entries: { file: string; src: string; hits: OwnershipHit[] }[] = [];
  let totalHits: usize = 0;
  let hitFiles: usize = 0;
  for (const path of collected.files) {
    const shown = fromHere(path);
    try {
      const report = analyzeTsOwnershipFile(path);
      totalHits += report.hits.length;
      if (report.hits.length > 0) hitFiles++;
      if (json) {
        entries.push({ file: shown, src: report.src, hits: report.hits });
      } else if (report.hits.length > 0) {
        console.log(formatOwnershipHuman(shown, report.src, report.hits));
      }
    } catch (e) {
      console.error(
        `fishc lint --ownership: can't read '${shown}': ${(e as { message: string }).message}`,
      );
      code = 1;
    }
  }
  if (json) {
    console.log(formatOwnershipJson(entries));
  } else {
    console.log(
      `${totalHits} ownership warning${totalHits === 1 ? "" : "s"} in ${hitFiles} file${hitFiles === 1 ? "" : "s"}`,
    );
  }
  return totalHits > 0 ? 1 : code;
}

// `fishc check --ts` (and automatic TS mode for `.ts`/`.tsx` or `tsconfig.json` projects):
// type-checks plain TypeScript with TypeScript semantics, no ownership errors, and no binary.
function runTsCheck(target: string, json: boolean): i64 {
  const result = checkTsProject(target);
  for (const msg of result.problems) console.error(msg);
  if (json) {
    console.log(formatTsCheckJson(result, (p) => fromHere(p)));
  } else if (result.diagnostics.length > 0) {
    console.error(formatTsCheckHuman(result, (p) => fromHere(p)));
    console.error(
      `Found ${result.diagnostics.length} TypeScript error${result.diagnostics.length === 1 ? "" : "s"} in ${result.files.length} file${result.files.length === 1 ? "" : "s"}.`,
    );
  }
  return result.diagnostics.length > 0 || result.problems.length > 0 ? 1 : 0;
}

/** @throws {IoError} */
function lintPaths(
  paths: string[],
  fixing: boolean,
  rules: string[] | undefined,
  json: boolean,
  diff: boolean,
): i64 {
  let code = 0;
  const say = (line: string) => {
    if (json || diff) console.error(line);
    else console.log(line);
  };
  const renaming = rules === undefined || rules.includes("A10");
  let reported: {
    file: string;
    rule: string;
    action: string;
    level: string;
    message: string;
    start: usize;
    end: usize;
    line: usize;
    column: usize;
    endLine: usize;
    endColumn: usize;
  }[] = [];
  const problem = (message: string) => {
    console.error(message.replace(/^fishc fmt/, "fishc lint"));
    code = 1;
  };
  let files: { path: string; named: boolean }[] = [];
  for (const path of paths) {
    if (!existsSync(path)) problem(`fishc lint: can't find '${path}'`);
    else if (statSync(path).isDirectory()) {
      let problems: string[] = [];
      const found = fishFiles(path, problems);
      for (const message of problems) problem(message);
      for (const f of found) files.push({ path: f, named: false });
    } else files.push({ path, named: true });
  }
  // Each package's edition and `[lint]` levels, by its manifest. A manifest that can't be read is
  // reported once, as "broken", and its files are skipped; read `quiet`, for the levels alone over a
  // file whose edition is decided elsewhere, its error is left for a file whose edition it decides.
  let packages = new Map<
    string,
    { edition: Edition | "broken"; lint: LintLevel[] }
  >();
  const packaged = (
    file: string,
    quiet: boolean,
  ): { edition: Edition | "broken"; lint: LintLevel[] } | undefined => {
    const manifest = findManifest(dirname(file));
    if (manifest === undefined) return undefined;
    if (!packages.has(manifest)) {
      try {
        const pkg = loadManifest(manifest);
        let lint: LintLevel[] = [];
        if (pkg.lint !== undefined) lint = pkg.lint!.clone();
        const edition: Edition | "broken" = pkg.edition;
        packages.set(manifest, { edition, lint });
      } catch (e) {
        if (quiet) return undefined;
        packages.set(manifest, { edition: "broken", lint: [] });
        throw e;
      }
    }
    const found = packages.get(manifest);
    if (found === undefined) return undefined;
    return found.clone();
  };
  // The `.ts` files named that move to their `.fsh` names under `--fix`, settled before any file is
  // written: each parses, its fixes apply, and no file has its `.fsh` name. Imports are renamed
  // against these and the `.fsh` files already there, and only then.
  let settled = new Set(
    files
      .filter(
        (f) =>
          renaming &&
          f.named &&
          f.path.endsWith(".ts") &&
          !f.path.endsWith(".d.ts") &&
          !existsSync(`${f.path.slice(0, -3)}.fsh`) &&
          fixes(f.path),
      )
      .map((f) => resolve(f.path)),
  );
  // The files written with an import of each settled file's `.fsh` name.
  let importers = new Map<string, string[]>();
  const noFiles: string[] = [];
  let hits = 0;
  let changed = 0;
  let jsonFiles = 0;
  // Hits at a rule's "error" level, which fail the lint.
  let failing = 0;
  // A file a fix left unparsable, which fixedText has reported.
  let unfixable = false;
  // Whether a diff was printed.
  let patched = false;
  let lintSession: Session | undefined = undefined;
  let lintScopes = new Map<string, InterfaceScope>();
  if (files.length > 1) {
    let parsedForScopes: { path: string; program: Stmt[] }[] = [];
    for (const { path, named } of files) {
      if (named && path.endsWith(".d.ts")) continue;
      try {
        const text = readFileSync(path, "utf8");
        let ids: Ids = { last: 0 };
        parsedForScopes.push({
          path: resolve(path),
          program: parse(text, ids, true),
        });
      } catch (_e) {}
    }
    lintScopes = projectInterfaceScopes(parsedForScopes);
  }
  for (const { path, named } of files) {
    let at = path;
    let shown = fromHere(path);
    let src = "";
    try {
      if (named && path.endsWith(".d.ts")) {
        say(
          `fishc lint: '${shown}' is a declaration file, which describes JavaScript rather than holding code to port, so it isn't linted`,
        );
        continue;
      }
      src = readFileSync(path, "utf8");
      const typescript = named && path.endsWith(".ts");
      let edition: Edition | "broken" = "native";
      const written = directive(src)?.edition;
      if (typescript) edition = "ts-compat";
      else if (written !== undefined) edition = written;
      else {
        const inPackage = packaged(path, false);
        if (inPackage !== undefined) edition = inPackage.edition;
      }
      if (edition === "broken") continue;
      if (edition === "rc") {
        if (named)
          say(
            `fishc lint: '${shown}' is in the rc edition, so there's nothing to lint`,
          );
        continue;
      }
      let given: LintLevel[] = [];
      const pkg = packaged(path, true);
      if (pkg !== undefined) given = pkg.lint.clone();
      const levelOf = (rule: string): string =>
        given.find((l) => l.rule === rule)?.level ?? "error";
      let wanted = rules === undefined ? undefined : [...rules!];
      if (given.some((l) => l.level === "off"))
        wanted = (rules === undefined ? [...RULES] : [...rules!]).filter(
          (r) => levelOf(r) !== "off",
        );
      let found: Hit[] = [];
      if (edition === "native") {
        let nativeSrc = src;
        let nativeTruthFixed: usize = 0;
        const wantTruthiness = wanted === undefined || wanted.includes("A16");
        if (fixing && wantTruthiness) {
          const tr = rewriteTruthinessInText(src, resolve(path));
          if (tr.fixed > 0 && tr.text !== src) {
            nativeTruthFixed = tr.fixed;
            nativeSrc = tr.text;
            if (!diff) {
              const failed = rewrite(path, nativeSrc, Buffer.from(src));
              if (failed !== undefined) {
                problem(`fishc lint: can't write '${shown}': ${failed}`);
                continue;
              }
            }
          }
        }
        if (nativeTruthFixed > 0 && diff) {
          printed(unifiedDiff(src, nativeSrc, shown));
          patched = true;
          found = [];
        } else {
          let nativeHits: Hit[] = [];
          let threwCompile: CompileError | undefined = undefined;
          try {
            nativeHits = needlessIn(
              lintSession,
              path,
              findManifest(dirname(path)),
              nativeSrc,
              wanted,
            );
          } catch (e) {
            if (e instanceof CompileError) threwCompile = e;
            else throw e;
          }
          if (threwCompile !== undefined) {
            const trHits: Hit[] = wantTruthiness
              ? unsuppressedHits(
                  nativeSrc,
                  truthinessHits(nativeSrc, resolve(path)),
                  wanted,
                )
              : [];
            if (trHits.length > 0) {
              found = trHits;
            } else if (nativeTruthFixed === 0) {
              throw threwCompile!;
            }
          } else {
            found = unsuppressedHits(nativeSrc, nativeHits, wanted);
          }
          // A guided hit, as C1's, has no edit and stays reported.
          const fixable = found.filter((h) => h.edits !== undefined).length;
          if (fixing && fixable > 0 && diff) {
            printed(unifiedDiff(nativeSrc, withEdits(nativeSrc, found), shown));
            patched = true;
            found = found.filter((h) => h.edits === undefined);
          } else if (fixing && fixable > 0) {
            const failed = rewrite(
              path,
              withEdits(nativeSrc, found),
              Buffer.from(nativeSrc),
            );
            if (failed !== undefined) {
              problem(`fishc lint: can't write '${shown}': ${failed}`);
              continue;
            }
            say(`fixed ${nativeTruthFixed + fixable} in ${shown}`);
            found = found.filter((h) => h.edits === undefined);
          } else if (fixing && nativeTruthFixed > 0) {
            say(`fixed ${nativeTruthFixed} in ${shown}`);
          }
        }
      } else {
        let parsing: Ids = { last: 0 };
        parse(src, parsing, true);
        const ts = configOf(path, src);
        const wantTruthiness = wanted === undefined || wanted.includes("A16");
        if (fixing) {
          const to =
            typescript && renaming ? `${path.slice(0, -3)}.fsh` : undefined;
          if (to !== undefined && existsSync(to)) {
            problem(
              `fishc lint: '${shown}' isn't fixed, since '${fromHere(to)}', its Fish name, already exists`,
            );
            continue;
          }
          const scope = lintScopes.get(resolve(path));
          const fixedRes = fixedText(
            src,
            shown,
            importsOf(path, settled),
            wanted,
            ts,
            scope,
          );
          let text = fixedRes.text;
          let fixed = fixedRes.fixed;
          if (text === undefined) {
            unfixable = true;
            continue;
          }
          if (wantTruthiness) {
            const tr = rewriteTruthinessInText(text!, resolve(to ?? path));
            if (tr.fixed > 0 && tr.text !== text!) {
              text = tr.text;
              fixed += tr.fixed;
            }
          }
          if (diff && (text! !== src || to !== undefined)) {
            const moved = to === undefined ? shown : fromHere(to);
            printed(
              `${to === undefined ? "" : `diff --git a/${shown} b/${moved}\nrename from ${shown}\nrename to ${moved}\n`}${unifiedDiff(src, text!, shown, moved)}`,
            );
            patched = true;
          } else if (text! !== src || to !== undefined) {
            const failed = rewrite(path, text!, Buffer.from(src), to);
            if (failed !== undefined) {
              const target = resolve(path);
              settled.delete(target);
              const pointing = importers.get(target) ?? [...noFiles];
              const stranded =
                pointing.length > 0
                  ? `; ${pointing.map((p) => `'${p}'`).join(", ")} already import${pointing.length === 1 ? "s" : ""} its '.fsh' name, which isn't there`
                  : "";
              problem(
                `fishc lint: can't write '${shown}': ${failed}${stranded}`,
              );
              continue;
            }
          }
          for (const target of settledImports(path, src, settled))
            importers.set(target, [
              ...(importers.get(target) ?? [...noFiles]),
              to !== undefined ? fromHere(to) : shown,
            ]);
          if (fixed > 0 && !diff) say(`fixed ${fixed} in ${shown}`);
          if (to !== undefined) {
            at = to;
            shown = fromHere(to);
            if (!diff) say(`renamed ${fromHere(path)} to ${shown}`);
          }
          src = text!;
        }
        let numbering: Ids = { last: 0 };
        const scope = lintScopes.get(resolve(path));
        let rawHits = migrations(
          parseWithComments(src, numbering),
          src,
          importsOf(path, settled),
          ts,
          scope === undefined ? undefined : scope.clone(),
          typescript,
        ).filter((h) => wanted === undefined || wanted.includes(h.rule));
        if (wantTruthiness) {
          let th = truthinessHits(src, resolve(at));
          th.reverse();
          while (th.length > 0) rawHits.push(th.pop()!);
        }
        found = unsuppressedHits(src, rawHits, wanted);
      }
      found.sort((a, b) =>
        a.start !== b.start
          ? (a.start as i64) - (b.start as i64)
          : (a.end as i64) - (b.end as i64),
      );
      if (at.endsWith(".ts") && renaming && levelOf("A10") !== "off")
        found.unshift({
          rule: "A10",
          action: "auto",
          start: 0,
          end: 0,
          key: "migrate.fileRenamed",
          args: [basename(at, ".ts")],
        });
      let reportable = 0;
      for (const hit of found) {
        // A reject rule's hit says what its rule asks for instead.
        let args: string[] = [];
        if (hit.args !== undefined) args = [...hit.args!];
        const raised = catalogued(
          "E0802",
          hit.key ?? `migrate.reject${hit.rule}`,
          args,
          hit.start,
          hit.end,
        );
        const message = raised.message;
        const explicit = given.find((l) => l.rule === hit.rule)?.level;
        const level =
          explicit !== undefined
            ? explicit
            : hit.action === "note"
              ? "note"
              : "error";
        if (level === "error") failing++;
        if (hit.action !== "note") reportable++;
        if (!json) {
          say(
            formatError(
              raised,
              shown,
              src,
              level === "warn"
                ? `${hit.action} ${hit.rule} (warning)`
                : `${hit.action} ${hit.rule}`,
            ),
          );
          continue;
        }
        const from = locate(src, hit.start);
        const until = locate(src, hit.end);
        reported.push({
          file: shown,
          rule: hit.rule,
          action: hit.action,
          level,
          message,
          start: hit.start,
          end: hit.end,
          line: from.line,
          column: from.col,
          endLine: until.line,
          endColumn: until.col,
        });
      }
      hits += reportable;
      if (reportable > 0) changed++;
      if (found.length > 0) jsonFiles++;
    } catch (e) {
      if (!(e instanceof CompileError))
        problem(
          `fishc lint: can't read '${shown}': ${(e as { message: string }).message}`,
        );
      // A manifest's error carries its own source; any other is in this file.
      else problem(formatError(e, shown, src));
    }
  }
  if (json)
    console.log(indented(JSON.stringify({ hits: reported, files: jsonFiles })));
  else say(`${hits} to change in ${changed} file${changed === 1 ? "" : "s"}`);
  return failing > 0 || unfixable || patched ? 1 : code;
}

// What the tsconfig.json over the TS-compat file at `path` decides for the lint, its path shown
// from here; a config that can't be read is a CompileError at the file's start, as the lint reports
// one.
/** @throws {CompileError} */
function configOf(path: string, src: string): TsOptions | undefined {
  try {
    let ts = tsOptions(path, src);
    if (ts !== undefined) ts.config = fromHere(ts.config);
    return ts;
  } catch (e) {
    throw new CompileError(
      "E0802",
      `the tsconfig.json over this file can't be read: ${(e as { message: string }).message}`,
      0,
      0,
    );
  }
}

// The files of `settled` that the file at `path`, with text `src`, imports by a relative path,
// whose imports its fixes rename.
/** @throws {CompileError} */
function settledImports(
  path: string,
  src: string,
  settled: Ref<Set<string>>,
): string[] {
  let found: string[] = [];
  let ids: Ids = { last: 0 };
  for (const s of parse(src, ids)) {
    let module: string | undefined = undefined;
    if (s.kind === "import" || s.kind === "exportAll") module = s.module;
    else if (s.kind === "exportNamed") module = s.module;
    if (module === undefined || !module.startsWith(".")) continue;
    const target = resolve(dirname(path), module);
    if (settled.has(target) && !found.includes(target)) found.push(target);
  }
  return found;
}

// Compact JSON laid out as `JSON.stringify(value, null, 2)` lays it out: each member on a line of
// its own, two spaces deeper than its container, with empty containers kept as `{}` and `[]`.
export function indented(json: string): string {
  let out: string[] = [];
  let depth = 0;
  let quoted = false;
  for (let i = 0; i < json.length; i++) {
    const c = json[i]!;
    if (quoted) {
      out.push(c);
      if (c === "\\") {
        out.push(json[i + 1]!);
        i++;
      } else if (c === '"') quoted = false;
      continue;
    }
    if (c === '"') {
      quoted = true;
      out.push(c);
    } else if (c === "{" || c === "[") {
      const next = json[i + 1];
      if (next === "}" || next === "]") {
        out.push(c + next);
        i++;
      } else {
        depth++;
        out.push(`${c}\n${"  ".repeat(depth)}`);
      }
    } else if (c === "}" || c === "]") {
      depth--;
      out.push(`\n${"  ".repeat(depth)}${c}`);
    } else if (c === ",") out.push(`,\n${"  ".repeat(depth)}`);
    else if (c === ":") out.push(": ");
    else out.push(c);
  }
  return out.join("");
}

// A copy of `flags`, for a session of its own.
function flagsCopy(flags: Ref<BuildFlag[]>): BuildFlag[] {
  return flags.map((f) => ({ name: f.name, value: f.value }));
}

// Each `--flag name` or `--flag name=value`, the last one given for a name winning.
function buildFlagsOf(given: string[]): BuildFlag[] {
  let flags: BuildFlag[] = [];
  for (const g of given) {
    const at = g.indexOf("=");
    const name = at < 0 ? g : g.slice(0, at);
    if (!/^[A-Za-z_][A-Za-z0-9_.-]*$/.test(name))
      fail(
        `fishc: '--flag ${g}' names no flag; a flag is a name such as 'fast' or 'level=3', starting with a letter`,
      );
    const value = at < 0 ? null : g.slice(at + 1);
    const known = flags.findIndex((f) => f.name === name);
    if (known >= 0) flags.splice(known, 1);
    flags.push({ name, value });
  }
  return flags;
}

// A session for one build, with the lockfile kept as it is when `locked`, timed when `timed` or
// when `json` names where to write the times, and reading no cached check when `checking`.
function sessionWith(
  locked: boolean,
  timed: boolean,
  checking = false,
  json?: string,
  backend?: string,
  flags: BuildFlag[] = [],
  timingsFunctions = false,
): BuildSession {
  let made = cachedSession();
  if (flags.length > 0) made.build = { triple: "", release: false, flags };
  const chosen = backend ?? process.env.FISH_BACKEND;
  if (chosen !== undefined && chosen !== "native" && chosen !== "llvm")
    fail(`fishc: the backend '${chosen!}' isn't one; give native or llvm`);
  made.backend = chosen;
  made.locking.locked = locked;
  // FISH_MEM=1 records what the process holds as each stage ends, as stages are timed.
  const memory = process.env.FISH_MEM === "1";
  // FISH_MEM_STOP=<stage> ends the process as that stage ends, with the same readings.
  const stop = process.env.FISH_MEM_STOP;
  if (stop !== undefined && !STOP_STAGES.includes(stop!))
    fail(
      `fishc: FISH_MEM_STOP names '${stop!}', which is no stage to stop after; give ${STOP_STAGES.join(", ")}`,
    );
  if (timed || json !== undefined || memory || stop !== undefined) {
    let timings = newTimings();
    timings.report = timed;
    if (timingsFunctions) timings.functions = newFunctionTimings();
    if (json !== undefined) timings.json = json!;
    if (memory || stop !== undefined)
      timings.memory = new Map<string, Reading>();
    if (stop !== undefined) timings.stop = stop!;
    // FISH_USAGE=1 records each stage's CPU time and the peaks of fishc and of clang.
    if (process.env.FISH_USAGE === "1")
      timings.usage = {
        cpu: new Map<string, f64>(),
        peaks: new Map<string, Peaks>(),
        inner: 0,
      };
    made.timings = timings;
  }
  if (checking) {
    made.checkCache = false;
    made.comptimeCache = false;
  }
  return made;
}

// Codegen's own parts, which watch's timings show apart since a rebuild may skip only some.
const CODEGEN_PARTS = [
  "codegen names",
  "codegen setup",
  "codegen comptime",
  "codegen sharing",
  "codegen functions",
  "codegen tail",
  "codegen assembly",
  "codegen kept",
  "codegen bundle",
];
const OTHER_PARTS = [
  "reload compare",
  "reload read",
  "reload classify",
  "split names",
  "split items",
  "split reach",
  "split parts",
];

// What one of `fishc watch`'s builds takes.
type Rebuild = {
  entry: string;
  binary: string;
  links: string[];
  release: boolean;
  panic: Panic;
  leaks: boolean;
  profile: Profiling;
  debug: boolean;
  locked: boolean;
  timed: boolean;
  verify: boolean;
  manifest: string | undefined;
  flags: BuildFlag[];
  hotPatch: boolean;
  patchDir: string | undefined;
};

// One of `fishc watch`'s builds: whether it built, and the files it read or looked for.
function rebuilt(r: Ref<Rebuild>, kept: Kept | undefined): Rebuilt {
  let loaded: string[] = [];
  try {
    const start = performance.now();
    let made = builtKept(
      sessionWith(
        r.locked,
        r.timed,
        false,
        undefined,
        undefined,
        flagsCopy(r.flags),
      ),
      r.entry,
      r.binary,
      r.release,
      r.panic,
      [...r.links],
      hostTarget(),
      r.leaks,
      r.debug,
      loaded,
      kept,
      r.manifest,
      true,
      r.profile,
      r.hotPatch,
    );
    const stages = [
      "reload",
      ...FRONT_END,
      "codegen",
      "instrument",
      "split",
      ...NATIVE_STAGES,
    ];
    reportTimings(
      made.session,
      [
        "reload",
        ...FRONT_END,
        "codegen",
        ...CODEGEN_PARTS,
        "instrument",
        "split",
        ...OTHER_PARTS,
        ...NATIVE_STAGES,
      ],
      start,
    );
    // What no stage holds, so a rebuild's time is all accounted for.
    if (made.session.timings !== undefined) {
      let staged: f64 = 0;
      for (const s of stages) staged += made.session.timings!.ms.get(s) ?? 0;
      console.error(
        `other    ${(performance.now() - start - staged).toFixed(1).padStart(9)} ms`,
      );
    }
    if (r.timed && made.kept.emitted !== undefined && made.kept.carried > 0) {
      const why = [...made.kept.emitted!.refusals]
        .map(([k, n]) => `${n} ${k}`)
        .join(", ");
      console.error(
        `codegen emitted ${made.kept.emitted!.reemitted} of ${made.kept.emitted!.made.size} functions again${why === "" ? "" : ` (${why})`}`,
      );
    }
    for (const w of made.warnings)
      console.error(painted(w, r.entry, textOf(r.entry), "warning"));
    // Only a build from what an earlier one kept can differ from a clean one.
    saved(made.kept.carried, made.ir, made.warnings);
    if (made.kept.carried > 0 && r.verify)
      verified(r, { ir: made.ir.join("\n"), warnings: [...made.warnings] });
    if (r.manifest !== undefined) refreshImports(dirname(r.manifest!));
    if (r.hotPatch)
      made.kept.hotPatchSnapshot = snapshotProgram(
        made.kept.checked,
        made.kept.loaded,
        made.ir,
      );
    return { built: true, loaded, kept: made.kept };
  } catch (e) {
    if (e instanceof CompileError) {
      console.error(painted(e, r.entry, textOf(r.entry)));
      verified(r, e);
    } else console.error(`fishc: ${(e as { message: string }).message}`);
    return { built: false, loaded, kept: undefined };
  }
}

// Attempts to hot-patch only changed function bodies into the running watched binary, falling
// back to a full rebuild and restart when signatures, types, top-level state, or patching fail.
function patched(r: Ref<Rebuild>, kept: Kept | undefined): PatchResult {
  if (!r.hotPatch || r.patchDir === undefined || kept === undefined)
    return { kind: "restart", reason: "hot-patch unavailable", kept };
  if (kept.hotPatchSnapshot === undefined)
    return { kind: "restart", reason: "no prior snapshot", kept };
  const prevSnapshot = kept.hotPatchSnapshot!.clone();
  let loaded: string[] = [];
  try {
    let session = sessionWith(
      r.locked,
      r.timed,
      false,
      undefined,
      undefined,
      flagsCopy(r.flags),
    );
    let { core } = apart(session);
    core.build = buildFor(core.build, hostTarget().triple, r.release);
    let made = compiledKept(
      core,
      r.entry,
      r.release,
      r.panic,
      r.leaks,
      r.debug,
      loaded,
      kept,
      r.manifest,
      true,
      r.profile,
      true,
    );
    const nextSnapshot = snapshotProgram(
      made.kept.checked,
      made.kept.loaded,
      made.ir,
    );
    const decision = classifyHotPatch(prevSnapshot!, nextSnapshot);
    if (decision.kind === "restart") {
      made.kept.hotPatchSnapshot = nextSnapshot;
      return { kind: "restart", reason: decision.reason, kept: made.kept };
    }
    if (decision.kind === "noop") {
      made.kept.hotPatchSnapshot = nextSnapshot;
      return { kind: "noop", loaded, kept: made.kept };
    }
    const patchIr = buildPatchIr(made.ir, decision.symbols);
    if (patchIr === undefined) {
      made.kept.hotPatchSnapshot = nextSnapshot;
      return {
        kind: "restart",
        reason: "changed symbol missing from IR",
        kept: made.kept,
      };
    }
    const suffix = process.platform === "darwin" ? "dylib" : "so";
    const libPath = join(
      r.patchDir!,
      `patch-${Date.now()}-${made.kept.carried}.${suffix}`,
    );
    compilePatchLibrary(patchIr!, libPath);
    for (const w of made.warnings)
      console.error(painted(w, r.entry, textOf(r.entry), "warning"));
    made.kept.hotPatchSnapshot = nextSnapshot;
    return {
      kind: "patched",
      names: decision.names,
      library: libPath,
      loaded,
      kept: made.kept,
    };
  } catch (e) {
    if (e instanceof CompileError) {
      console.error(painted(e, r.entry, textOf(r.entry)));
      return { kind: "restart", reason: "compile error", kept: undefined };
    }
    return {
      kind: "restart",
      reason: `hot-patch failed: ${(e as { message: string }).message}`,
      kept: undefined,
    };
  }
}

// With FISH_WATCH_IR set to a directory, each build's IR and warnings are written there, named by
// how many builds in a row it follows from what one kept, to compare with a clean build later
// when there's no memory for both at once.
function saved(
  carried: usize,
  ir: Ref<string[]>,
  warnings: Ref<CompileError[]>,
): void {
  const dir = process.env.FISH_WATCH_IR;
  if (dir === undefined) return;
  try {
    mkdirSync(dir!, { recursive: true });
    writeFileSync(join(dir!, `build-${carried}.ll`), ir.join("\n"));
    writeFileSync(
      join(dir!, `build-${carried}.warnings`),
      warnings.map((w) => `${w.code} ${w.message}`).join("\n"),
    );
  } catch (e) {
    console.error(
      `[fishc] can't save the build's IR in ${dir!}: ${(e as { message: string }).message}`,
    );
  }
}

// With `--verify`, says when a build from what watch kept differs from a clean one.
function verified(
  r: Ref<Rebuild>,
  got: Ref<{ ir: string; warnings: CompileError[] } | CompileError>,
): void {
  if (!r.verify) return;
  try {
    const wrong = cleanDifference(
      sessionWith(
        r.locked,
        false,
        true,
        undefined,
        undefined,
        flagsCopy(r.flags),
      ),
      r.entry,
      r.release,
      r.panic,
      r.leaks,
      r.debug,
      got,
      r.profile,
    );
    console.error(
      wrong === undefined
        ? "[fishc] verified: the build matches a clean one"
        : `[fishc] verify failed: ${wrong}`,
    );
  } catch (e) {
    console.error(
      `[fishc] verify failed: ${(e as { message: string }).message}`,
    );
  }
}

// A file's text to show an error against, or none when it can't be read, as when it was removed
// while being watched.
function textOf(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (_e) {
    return "";
  }
}

// `path` from the working directory, or as it is when that is where it is.
function fromHere(path: string): string {
  const here = relative(process.cwd(), path);
  return here === "" ? path : here;
}

// Whether the TS-compat file at `path` reads, parses and takes its fixes, as a `.ts` file must
// before `--fix` moves it to its `.fsh` name.
function fixes(path: string): boolean {
  try {
    fix(readFileSync(path, "utf8"), () => undefined);
    return true;
  } catch {
    return false;
  }
}

// The file's text with its auto fixes, or undefined, said, when a fix left text that doesn't
// parse, which would be the lint's mistake.
function fixedText(
  src: string,
  shown: string,
  fsh: Imported,
  rules: Ref<string[] | undefined>,
  ts: Ref<TsOptions | undefined>,
  interfaces: Ref<InterfaceScope | undefined>,
): { text?: string; fixed: usize } {
  try {
    return fix(
      src,
      (specifier) => fsh(specifier),
      rules === undefined ? undefined : [...rules],
      ts === undefined ? undefined : ts.clone(),
      interfaces === undefined ? undefined : interfaces.clone(),
    );
  } catch (e) {
    console.error(
      `fishc lint: '${shown}' was left as it was, because a fix gave text that doesn't parse (${(e as { message: string }).message}); please report it`,
    );
    return { fixed: 0 };
  }
}

// The vendored JS engine, compiled into a program only when it calls the engine.
// Found when a build needs them rather than while compiling, which a compiler built by Fish would
// otherwise do.
export function engineDir(): string {
  return join(sourceRoot(), "vendor", "quickjs-ng");
}

export function engineSources(): string[] {
  let sources: string[] = [];
  for (const f of ["quickjs.c", "libregexp.c", "libunicode.c", "dtoa.c"])
    sources.push(join(engineDir(), f));
  return sources;
}

// The targets whose toolchains have no libz to link, for which zlib is compiled from source.
const bundlesZlib = (triple: string) => isWasm(triple) || isWindows(triple);
function zlibDir(): string {
  return join(sourceRoot(), "vendor", "zlib");
}

/** @throws {IoError} */
function addZlibUnits(units: Mut<Unit[]>, flags: Ref<string[]>): void {
  for (const f of [
    "adler32",
    "crc32",
    "deflate",
    "inflate",
    "inffast",
    "inftrees",
    "trees",
    "zutil",
  ])
    units.push({
      name: `zlib-${f}`,
      args: ["-x", "c", join(zlibDir(), `${f}.c`), ...flags, "-w"],
      inputs: files(zlibDir()),
    });
}

// Whether the IR calls into the JS engine: an instruction, not a declaration or a string's bytes.
// The lines of the IR holding `name`. A program's IR runs to hundreds of megabytes and these names
// are rare, so a regex is run over each line found rather than over the whole text.
function linesWith(pieces: Ref<string[]>, name: string): string[] {
  let out: string[] = [];
  for (const ir of pieces) {
    let at = ir.indexOf(name);
    while (at >= 0) {
      let end = ir.indexOf("\n", at);
      if (end < 0) end = ir.length as i64;
      out.push(ir.slice(ir.lastIndexOf("\n", at) + 1, end));
      at = ir.indexOf(name, end);
    }
  }
  return out;
}

// The length of the text pieces of IR make, joined by newlines.
function lengthOf(pieces: Ref<string[]>): usize {
  let n: usize = pieces.length > 0 ? pieces.length - 1 : 0;
  for (const p of pieces) n += p.length;
  return n;
}

// The IR in pieces as a sanitizer build gives clang it, each function marked for its sanitizer.
function instrumentedPieces(pieces: string[], target: Ref<Target>): string[] {
  if (!instruments(target)) return pieces;
  return pieces.map((p) => forTarget(instrumented(p, target), target));
}

// Whether the IR codegen gives is rewritten for `target` before it is split.
const instruments = (target: Ref<Target>) =>
  target.sanitize !== undefined || isWindows(target.triple);

export const callsEngine = (ir: Ref<string[]>) =>
  linesWith(ir, "@fsh_rt_js_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@fsh_rt_js_/.test(l),
  );

// Whether the IR calls into the OpenSSL half of the runtime, as fetch, serve and the tls module do
// for TLS, and the postgres module and WebSocket handshakes for hashes. A function std declares
// itself is called by its quoted name.
export const callsTls = (ir: Ref<string[]>) =>
  [...linesWith(ir, "fsh_rt_tls_"), ...linesWith(ir, "fsh_rt_crypto_")].some(
    (l) =>
      /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_(?:tls|crypto)_/.test(
        l,
      ),
  );

// Whether the IR calls into the zlib half of the runtime, as the zlib module does.
export const callsZlib = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_zlib_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_zlib_/.test(l),
  );

// Whether the IR calls into the hot-patch runtime.
export const callsHotPatch = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_hotpatch_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_hotpatch_/.test(l),
  );

// Whether the IR calls into the brotli half of the runtime, as the compress and zlib modules do.
export const callsBrotli = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_brotli_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_brotli_/.test(l),
  );

// Whether the IR calls into the zstd half of the runtime, as the compress, fetch and zlib modules do.
export const callsZstd = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_zstd_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_zstd_/.test(l),
  );

// Whether the IR calls into the image half of the runtime, as the image module does.
export const callsImage = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_image_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_image_/.test(l),
  );

// Whether the IR calls into the SQLite half of the runtime, as the sqlite module does.
export const callsUnicode = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_uni_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_uni_/.test(l),
  );
export const callsSqlite = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_sqlite_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_sqlite_/.test(l),
  );

// Whether the IR calls into the time zone half of the runtime, as Date's timeZone option does.
export const callsZones = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_zone_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_zone_/.test(l),
  );

// Whether the IR calls into the WebAssembly half of the runtime, as std:wasm's plugins do.
export const callsWasm = (ir: Ref<string[]>) =>
  linesWith(ir, "fsh_rt_wasm_").some((l) =>
    /^\s+(?:%\S+ = )?(?:call|invoke) [^"\n]*@"?fsh_rt_wasm_/.test(l),
  );

// The vendored WebAssembly runtime std:wasm runs plugins in: WAMR's classic interpreter with
// instruction metering for fuel, software bounds checks so it installs no signal handlers, and no
// WASI or AOT. Its sources are compiled into a program only when the program loads plugins.
function wamrDir(): string {
  return join(sourceRoot(), "vendor", "wamr", "core");
}

const WAMR_SOURCES = [
  "iwasm/common/wasm_runtime_common.c",
  "iwasm/common/wasm_native.c",
  "iwasm/common/wasm_exec_env.c",
  "iwasm/common/wasm_memory.c",
  "iwasm/common/wasm_loader_common.c",
  "iwasm/common/wasm_blocking_op.c",
  "iwasm/common/wasm_shared_memory.c",
  "iwasm/common/wasm_c_api.c",
  "iwasm/interpreter/wasm_loader.c",
  "iwasm/interpreter/wasm_runtime.c",
  "iwasm/interpreter/wasm_interp_classic.c",
  "shared/utils/bh_assert.c",
  "shared/utils/bh_bitmap.c",
  "shared/utils/bh_common.c",
  "shared/utils/bh_hashmap.c",
  "shared/utils/bh_leb128.c",
  "shared/utils/bh_list.c",
  "shared/utils/bh_log.c",
  "shared/utils/bh_queue.c",
  "shared/utils/bh_vector.c",
  "shared/utils/runtime_timer.c",
  "shared/mem-alloc/mem_alloc.c",
  "shared/mem-alloc/ems/ems_alloc.c",
  "shared/mem-alloc/ems/ems_gc.c",
  "shared/mem-alloc/ems/ems_hmu.c",
  "shared/mem-alloc/ems/ems_kfc.c",
  "shared/platform/common/posix/posix_clock.c",
  "shared/platform/common/posix/posix_malloc.c",
  "shared/platform/common/posix/posix_memmap.c",
  "shared/platform/common/posix/posix_thread.c",
  "shared/platform/common/posix/posix_time.c",
  "shared/platform/common/memory/mremap.c",
  "shared/platform/common/libc-util/libc_errno.c",
];

// std:wasm's glue and the runtime's sources as units for `target`, which must be macOS or Linux
// on ARM64 or x86-64, the platforms the runtime is vendored for.
/** @throws {IoError} */
function wasmUnits(target: Ref<Target>, flags: Ref<string[]>): Unit[] {
  const triple = target.triple !== "" ? target.triple : (hostTriple() ?? "");
  const cpu =
    triple.startsWith("aarch64") || triple.startsWith("arm64")
      ? "AARCH64"
      : triple.startsWith("x86_64")
        ? "X86_64"
        : "";
  if (
    cpu === "" ||
    isWasm(triple) ||
    isWindows(triple) ||
    isBareMetal(triple) ||
    isUnikernel(triple)
  )
    throw new IoError(
      `fishc build: std:wasm's plugin runtime isn't built for ${triple === "" ? "this machine" : triple}; build for macOS or Linux on ARM64 or x86-64`,
    );
  const platform = triple.includes("-apple-") ? "darwin" : "linux";
  const core = wamrDir();
  const defines = [
    "-DBH_MALLOC=wasm_runtime_malloc",
    "-DBH_FREE=wasm_runtime_free",
    `-DBH_PLATFORM_${platform.toUpperCase()}`,
    `-DBUILD_TARGET_${cpu}`,
    "-DWASM_ENABLE_INTERP=1",
    "-DWASM_ENABLE_FAST_INTERP=0",
    "-DWASM_ENABLE_AOT=0",
    "-DWASM_ENABLE_LIBC_BUILTIN=0",
    "-DWASM_ENABLE_LIBC_WASI=0",
    "-DWASM_ENABLE_INSTRUCTION_METERING=1",
    "-DWASM_ENABLE_BULK_MEMORY=1",
    "-DWASM_ENABLE_REF_TYPES=1",
    "-DWASM_DISABLE_HW_BOUND_CHECK=1",
    "-DWASM_DISABLE_STACK_HW_BOUND_CHECK=1",
    "-DWASM_DISABLE_WAKEUP_BLOCKING_OP=1",
  ];
  let includes: string[] = [];
  for (const dir of [
    "",
    "iwasm/include",
    "iwasm/common",
    "iwasm/interpreter",
    "shared/utils",
    "shared/mem-alloc",
    `shared/platform/${platform}`,
    "shared/platform/include",
    "shared/platform/common/libc-util",
  ])
    includes.push(`-I${join(core, dir)}`);
  const inputs = files(core);
  let units: Unit[] = [
    {
      name: "wasm",
      args: ["-x", "c", "-", ...flags, ...defines, ...includes, "-w"],
      stdin: WASM_NATIVE,
      inputs: inputs.clone(),
    },
  ];
  for (const source of [
    ...WAMR_SOURCES,
    `shared/platform/${platform}/platform_init.c`,
  ])
    units.push({
      name: `wamr-${basename(source, ".c")}`,
      args: [
        "-x",
        "c",
        join(core, source),
        ...vendoredFlags(flags),
        ...defines,
        ...includes,
        "-w",
      ],
      inputs: inputs.clone(),
    });
  const invoke = join(
    core,
    "iwasm",
    "common",
    "arch",
    cpu === "AARCH64" ? "invokeNative_aarch64.s" : "invokeNative_em64.s",
  );
  units.push({
    name: "wamr-invoke",
    args: ["-x", "assembler-with-cpp", invoke, ...flags, ...defines, "-w"],
    inputs,
  });
  return units;
}

// What links OpenSSL into a program calling the TLS runtime, when it was found, without which the
// runtime's TLS calls say how to install it, zlib into one calling the zlib runtime, libbrotlienc
// and libbrotlidec into one calling the brotli runtime, and the system's SQLite into one calling the SQLite runtime.
export function runtimeLinks(ir: Ref<string[]>, target: Ref<Target>): string[] {
  let libraries: string[] = [];
  if (callsZlib(ir) && !bundlesZlib(target.triple)) libraries.push("-lz");
  if (callsHotPatch(ir)) {
    const darwin =
      target.triple === ""
        ? process.platform === "darwin"
        : target.triple.includes("-apple-");
    if (darwin) libraries.push("-Wl,-export_dynamic");
    else if (elf(target)) {
      libraries.push("-ldl");
      libraries.push("-rdynamic");
    }
  }
  // Where brotli is missing, runtimeUnits gives stubs that say so when called.
  const brotli = callsBrotli(ir) ? findBrotli(target) : undefined;
  if (brotli !== undefined && "link" in brotli)
    for (const flag of brotli.link) libraries.push(flag);
  // Where zstd is missing, runtimeUnits gives stubs that say so when called.
  const zstd = callsZstd(ir) ? findZstd(target) : undefined;
  if (zstd !== undefined && "link" in zstd)
    for (const flag of zstd.link) libraries.push(flag);
  if (callsSqlite(ir)) libraries.push("-lsqlite3");
  const codecs = callsImage(ir) ? findImageCodecs(target) : undefined;
  if (codecs !== undefined && "link" in codecs)
    for (const flag of codecs.link) libraries.push(flag);
  // Where the allocator is missing, runtimeUnits refuses the build and says so.
  const allocator =
    target.allocator === undefined
      ? undefined
      : findAllocator(target, target.allocator!);
  if (allocator !== undefined && "link" in allocator)
    for (const flag of allocator.link) libraries.push(flag);
  if (!callsTls(ir)) return libraries;
  const openssl = findOpenSsl(target);
  const none: string[] = [];
  return [...("link" in openssl ? openssl.link : none), ...libraries];
}

// MemorySanitizer reports a read of memory only instrumented code marked as written, so a library
// clang didn't compile for it makes every value it hands back look uninitialized. libc is fine: the
// sanitizer's runtime intercepts its calls.
const UNINSTRUMENTED =
  "'--sanitize memory' takes every value an uninstrumented library writes for uninitialized, so it doesn't go with";

// The C half of the runtime as cached objects, with the engine's glue and sources when the
// program's IR calls the engine, and the TLS, zlib, brotli and SQLite halves when it calls those. They are built with unwind tables so a panic can unwind through
// them, and position-independent when `pic`, for a library. A `--leaks` build's runtime records
// each block's site, so it is an object of its own.
/** @throws {IoError} */
export function runtimeUnits(
  ir: Ref<string[]>,
  release: boolean,
  pic = false,
  target: Target = hostTarget(),
  leaks = false,
  profile: Profiling = false,
  overrides?: RuntimeUnitOverride[],
  sim = false,
): Unit[] {
  const activeOverrides: RuntimeUnitOverride[] = overrides ?? [];
  const js = callsEngine(ir);
  const useTlsC = usesCRuntimeUnit("tls", activeOverrides);
  const openssl = callsTls(ir) && useTlsC ? findOpenSsl(target) : undefined;
  const none: string[] = [];
  if (js && isWasm(target.triple))
    throw new IoError(
      `fishc build: npm packages run in the JS engine, which isn't built for ${target.triple}; build without --target, or without the package`,
    );
  const flags = [
    ...target.compile,
    "-funwind-tables",
    ...threading(target),
    ...optimization(release, target),
    ...(pic ? ["-fPIC"] : none),
    ...(js ? ["-I", engineDir()] : none),
  ];
  const tls =
    openssl === undefined ? "" : "missing" in openssl ? "-tls-missing" : "-tls";
  const allocator =
    target.allocator === undefined
      ? undefined
      : findAllocator(target, target.allocator!);
  if (allocator !== undefined && "missing" in allocator)
    throw new IoError(allocator.missing);
  const brotlienc =
    callsBrotli(ir) && usesCRuntimeUnit("brotli", activeOverrides)
      ? findBrotli(target)
      : undefined;
  const zstdenc =
    callsZstd(ir) && usesCRuntimeUnit("zstd", activeOverrides)
      ? findZstd(target)
      : undefined;
  const usePixelsC = usesCRuntimeUnit("pixels", activeOverrides);
  const useImageC = usesCRuntimeUnit("image", activeOverrides);
  const codecs =
    callsImage(ir) && (usePixelsC || useImageC)
      ? findImageCodecs(target)
      : undefined;
  if (target.sanitize === "memory") {
    let linked: string[] = [];
    if (openssl !== undefined && "compile" in openssl) linked.push("OpenSSL");
    if (
      callsZlib(ir) &&
      usesCRuntimeUnit("zlib", activeOverrides) &&
      !bundlesZlib(target.triple)
    )
      linked.push("zlib");
    if (brotlienc !== undefined && "compile" in brotlienc)
      linked.push("libbrotlienc");
    if (zstdenc !== undefined && "compile" in zstdenc) linked.push("libzstd");
    if (codecs !== undefined && "compile" in codecs)
      linked.push("the image codecs");
    if (allocator !== undefined && "compile" in allocator)
      linked.push(target.allocator!);
    if (linked.length > 0)
      throw new IoError(
        `fishc build: ${UNINSTRUMENTED} ${linked.join(", ")}, which this program links; build with '--sanitize address' instead`,
      );
  }
  const allocatorFlags =
    allocator !== undefined && "compile" in allocator
      ? [...allocator.compile, `-DFSH_ALLOC_${target.allocator!.toUpperCase()}`]
      : [...none];
  const unitKey = runtimeUnitCacheKey(activeOverrides);
  const unitTag =
    unitKey === ""
      ? ""
      : `-ru-${createHash("sha256").update(unitKey).digest("hex").slice(0, 8)}`;
  const name = `${js ? "runtime-js" : "runtime"}${tls}${leaks ? "-leaks" : ""}${sim ? "-sim" : ""}${target.ownership === true ? "-ownership" : ""}${profile === false ? "" : profilingFlag(profile).slice(1)}${target.allocator === undefined ? "" : `-${target.allocator!}`}${unitTag}`;
  // A debug build's runtime checks the order Locks are taken in.
  // A release build's runtime writes a crash report on a panic, naming the fishc that built it.
  const source = [
    ...(release
      ? ["#define FSH_RELEASE", `#define FSH_FISHC ${JSON.stringify(VERSION)}`]
      : ["#define FSH_LOCK_ORDER"]),
    nativeCoreSource(activeOverrides),
    ...(js ? [JS_NATIVE] : none),
    ...(openssl === undefined
      ? none
      : ["missing" in openssl ? tlsStub(openssl.missing) : TLS_NATIVE]),
  ].join("\n");
  const tlsFlags =
    openssl !== undefined && "compile" in openssl ? openssl.compile : [...none];
  const runtime: Unit = {
    name,
    args: [
      "-x",
      "c",
      "-",
      ...flags,
      ...tlsFlags,
      ...allocatorFlags,
      ...(leaks ? ["-DFSH_LEAK_SITES"] : none),
      ...(sim ? ["-DFSH_SIM_ENABLED"] : none),
      ...(target.ownership === true ? ["-DFSH_CHECK_OWNERSHIP"] : none),
      ...(profile === true
        ? ["-DFSH_PROFILE"]
        : profile === "heap"
          ? ["-DFSH_HEAP_PROFILE"]
          : profile === "trace"
            ? ["-DFSH_TRACE_RUNTIME"]
            : profile === "copies"
              ? ["-DFSH_COPY_SITES"]
              : none),
    ],
    stdin: source,
    inputs: js ? files(engineDir()) : none.clone(),
  };
  const engine: Unit[] = js
    ? engineSources().map((source): Unit => ({
        name: basename(source, ".c"),
        args: ["-x", "c", source, ...vendoredFlags(flags)],
        inputs: files(engineDir()),
      }))
    : [];
  const useZlibC = callsZlib(ir) && usesCRuntimeUnit("zlib", activeOverrides);
  const vendoredZlib = useZlibC && bundlesZlib(target.triple);
  const zlibFlags: string[] = vendoredZlib ? ["-I", zlibDir()] : [];
  const zlibInputs: string[] = vendoredZlib ? files(zlibDir()) : [];
  let zlib: Unit[] = useZlibC
    ? [
        {
          name: "zlib",
          args: ["-x", "c", "-", ...flags, ...zlibFlags],
          stdin: ZLIB_NATIVE,
          inputs: zlibInputs,
        },
      ]
    : [];
  if (vendoredZlib) addZlibUnits(zlib, flags);
  const brotli: Unit[] =
    brotlienc === undefined
      ? []
      : "compile" in brotlienc
        ? [
            {
              name: "brotli",
              args: ["-x", "c", "-", ...flags, ...brotlienc.compile],
              stdin: BROTLI_NATIVE,
              inputs: [],
            },
          ]
        : [
            {
              name: "brotli-missing",
              args: ["-x", "c", "-", ...flags],
              stdin: brotliStub(brotlienc.missing),
              inputs: [],
            },
          ];
  const zstd: Unit[] =
    zstdenc === undefined
      ? []
      : "compile" in zstdenc
        ? [
            {
              name: "zstd",
              args: ["-x", "c", "-", ...flags, ...zstdenc.compile],
              stdin: ZSTD_NATIVE,
              inputs: [],
            },
          ]
        : [
            {
              name: "zstd-missing",
              args: ["-x", "c", "-", ...flags],
              stdin: zstdStub(zstdenc.missing),
              inputs: [],
            },
          ];
  const image: Unit[] =
    codecs === undefined
      ? []
      : "compile" in codecs
        ? [
            {
              name: "image",
              args: [
                "-x",
                "c",
                "-",
                ...flags,
                ...(useImageC ? codecs.compile : none),
              ],
              stdin:
                (usePixelsC ? PIXELS_NATIVE : "") +
                (useImageC ? IMAGE_NATIVE : ""),
              inputs: [],
            },
          ]
        : [
            {
              name: "image-missing",
              args: ["-x", "c", "-", ...flags],
              stdin:
                (usePixelsC ? PIXELS_NATIVE : "") +
                (useImageC ? imageStub(codecs.missing) : ""),
              inputs: [],
            },
          ];
  const sqlite: Unit[] =
    callsSqlite(ir) && usesCRuntimeUnit("sqlite", activeOverrides)
      ? [
          {
            name: "sqlite",
            args: ["-x", "c", "-", ...flags],
            stdin: SQLITE_NATIVE,
            inputs: [],
          },
        ]
      : [];
  const unicode: Unit[] =
    callsUnicode(ir) && usesCRuntimeUnit("unicode", activeOverrides)
      ? [
          {
            name: "unicode",
            args: ["-x", "c", "-", ...flags],
            stdin: UNICODE_NATIVE,
            inputs: [],
          },
        ]
      : [];
  const zones: Unit[] =
    callsZones(ir) && usesCRuntimeUnit("zones", activeOverrides)
      ? [
          {
            name: "zones",
            args: ["-x", "c", "-", ...flags],
            stdin: ZONES_NATIVE,
            inputs: [],
          },
        ]
      : [];
  const wasm: Unit[] =
    callsWasm(ir) && usesCRuntimeUnit("wasm", activeOverrides)
      ? wasmUnits(target, flags)
      : [];
  let fishPorts: Unit[] = [];
  if (target.allocator === "fish") {
    const fishAllocPath = join(sourceRoot(), "src/runtime/fish/alloc.fsh");
    const fishAllocCorePath = join(
      sourceRoot(),
      "src/runtime/fish/alloc_core.fsh",
    );
    if (!existsSync(fishAllocPath))
      throw new IoError(
        `fishc: Fish allocator source missing at ${fishAllocPath}`,
      );
    fishPorts.push({
      name: "runtime-fish-alloc",
      args: [
        FISH_RUNTIME_UNIT,
        fishAllocPath,
        ...(release ? ["--release"] : none),
        ...(target.triple !== "" ? ["--target", target.triple] : none),
      ],
      inputs: [fishAllocPath, fishAllocCorePath],
    });
  }
  for (const spec of fishRuntimeUnits(activeOverrides)) {
    const needed =
      spec.group === "core" ||
      spec.name === "executor" ||
      (spec.name === "unicode" && callsUnicode(ir)) ||
      (spec.name === "zones" && callsZones(ir)) ||
      (spec.name === "tls" && callsTls(ir)) ||
      (spec.name === "zlib" && callsZlib(ir)) ||
      (spec.name === "brotli" && callsBrotli(ir)) ||
      (spec.name === "zstd" && callsZstd(ir)) ||
      ((spec.name === "pixels" || spec.name === "image") && callsImage(ir)) ||
      (spec.name === "sqlite" && callsSqlite(ir)) ||
      (spec.name === "wasm" && callsWasm(ir));
    if (!needed) continue;
    const fishPath = join(sourceRoot(), spec.fishSource);
    if (!existsSync(fishPath))
      throw new IoError(
        `fishc: runtime unit '${spec.name}' has no Fish port at ${fishPath}`,
      );
    let unitInputs: string[] = [fishPath];
    if (spec.name === "executor") {
      unitInputs.push(join(sourceRoot(), "src/runtime/fish/executor_core.fsh"));
    }
    if (spec.name === "reactor") {
      unitInputs.push(join(sourceRoot(), "src/runtime/fish/reactor_core.fsh"));
    }
    if (spec.name === "fs") {
      unitInputs.push(join(sourceRoot(), "src/runtime/fish/fs_core.fsh"));
    }
    if (spec.name === "net") {
      unitInputs.push(join(sourceRoot(), "src/runtime/fish/net_core.fsh"));
    }
    if (spec.name === "process") {
      unitInputs.push(join(sourceRoot(), "src/runtime/fish/process_core.fsh"));
    }
    fishPorts.push({
      name: `runtime-fish-${spec.name}`,
      args: [
        FISH_RUNTIME_UNIT,
        fishPath,
        ...(release ? ["--release"] : none),
        ...(target.triple !== "" ? ["--target", target.triple] : none),
      ],
      inputs: unitInputs,
    });
  }
  const shim = cShimLines(ir);
  const hotpatch: Unit[] = callsHotPatch(ir)
    ? [
        {
          name: "hotpatch",
          args: ["-x", "c", "-", ...flags],
          stdin: HOTPATCH_NATIVE,
          inputs: [],
        },
      ]
    : [];
  const identity: Unit[] = callsIdentity(ir)
    ? [
        {
          name: "identity",
          args: ["-x", "c", "-", ...flags],
          stdin: identitySource(ir, target.package),
          inputs: [],
        },
      ]
    : [];
  const c: Unit[] =
    shim.length > 0
      ? [
          {
            name: "cshim",
            args: ["-x", "c", "-", ...flags, "-w", "-fno-builtin"],
            stdin: [
              "#include <stddef.h>",
              "#include <stdint.h>",
              ...shim,
              "",
            ].join("\n"),
            inputs: [],
          },
        ]
      : [];
  return [
    runtime,
    ...fishPorts,
    ...engine,
    ...zlib,
    ...brotli,
    ...zstd,
    ...image,
    ...sqlite,
    ...unicode,
    ...zones,
    ...wasm,
    ...c,
    ...hotpatch,
    ...identity,
  ];
}

// Whether the program reads process.build, whose values a unit of their own gives at link time, so
// what changes with every commit or edit never reaches the checked program or its cached IR.
function callsIdentity(ir: Ref<string[]>): boolean {
  return ir.some((part) => part.includes('@"fsh_build_'));
}

// process.build's values: the version in the fish.toml at or above `dir`, the git commit `dir` is
// checked out at, a SHA-256 of the program's IR, and the time SOURCE_DATE_EPOCH gives, only when
// it is set, so a build stays reproducible; each empty when there is none.
/** @throws {IoError} */
function identitySource(ir: Ref<string[]>, dir: string | undefined): string {
  let hash = createHash("sha256");
  for (const part of ir) hash.update(part);
  let version = "";
  let commit = "";
  if (dir !== undefined) {
    const manifest = findManifest(dir!);
    if (manifest !== undefined) {
      try {
        version = readManifest(
          readFileSync(manifest!, "utf8"),
          dirname(manifest!),
        ).version;
      } catch (_e) {
        // A manifest that doesn't read gives no version; the build reports it elsewhere.
      }
    }
    const head = git(dir!, "rev-parse", "HEAD");
    if (head.status === 0)
      commit = new TextDecoder().decode(head.stdout).trim();
  }
  const epoch = process.env.SOURCE_DATE_EPOCH ?? "";
  const time = /^\d+$/.test(epoch)
    ? new Date((parseInt(epoch) ?? 0) * 1000).toISOString()
    : "";
  const field = (name: string, value: string): string =>
    `const char *fsh_build_${name}(void) { return ${JSON.stringify(value)}; }`;
  return [
    field("version", version),
    field("commit", commit),
    field("hash", hash.digest("hex")),
    field("time", time),
    "",
  ].join("\n");
}

// The C the module carries for its C functions taking or giving `@c` structs, which clang
// compiles so that each struct is passed as the target's C ABI passes it.
function cShimLines(ir: Ref<string[]>): string[] {
  let out: string[] = [];
  for (const line of linesWith(ir, "; fsh.c "))
    if (line.startsWith("; fsh.c ")) out.push(line.slice(8));
  return out;
}

// A build's optimization level. A sanitized dev build is optimized a little, as clang advises for
// its sanitizers: at -O0, clang for AArch64 misreads large aggregates passed by value to an
// address-sanitized function, so the program would quietly do something else.
function optimization(release: boolean, target: Ref<Target>): string[] {
  const level = target.opt;
  if (level !== undefined)
    return level === "0" && withoutGlobalIsel(false, target)
      ? ["-O0", "-fno-global-isel"]
      : [`-O${level!}`];
  if (release) return target.size === true ? ["-Oz"] : ["-O2"];
  if (target.sanitize !== undefined) return ["-O1"];
  return withoutGlobalIsel(release, target)
    ? ["-O0", "-fno-global-isel"]
    : ["-O0"];
}

// Whether a build is unoptimized ARM64 code for Linux. Clang selects that with GlobalISel, which
// in clang 18 crashes on a load of an empty aggregate, as a field of a literal type is, so those
// builds go without it.
function withoutGlobalIsel(release: boolean, target: Ref<Target>): boolean {
  if (release || target.sanitize !== undefined) return false;
  return target.triple === ""
    ? process.platform === "linux" && process.arch === "arm64"
    : target.triple.startsWith("aarch64-unknown-linux");
}

// An ELF executable gets a GNU build ID, which a crash report names, as Mach-O gets its UUID
// whatever the linker; not every Linux clang asks for one by default.
function buildIdFlags(target: Ref<Target>): string[] {
  return elf(target) ? ["-Wl,--build-id"] : [];
}

// Clang's command line for a program, its IR read from stdin unless `program` names it compiled
// already, linked with `objects`.
/** @throws {Error} */
function clangArgs(
  out: string,
  release: boolean,
  links: string[],
  objects: string[],
  shim?: Shim,
  target: Target = hostTarget(),
  program: string[] = ["-x", "ir", "-"],
  cc = "clang",
): string[] {
  const none: string[] = [];
  const chosen = linkerFlags(target);
  return [
    cc,
    ...target.compile,
    ...target.link,
    ...chosen,
    ...reproducibleFlags(target, chosen),
    ...icfFlags(target, chosen, release),
    ...thinLtoLinkFlags(target, chosen, release),
    ...buildIdFlags(target),
    ...program,
    "-x",
    "none",
    ...objects,
    "-funwind-tables",
    ...threading(target),
    "-o",
    out,
    ...optimization(release, target),
    "-lm",
    ...links.map((l) => `-l${l}`),
    ...(shim !== undefined ? [shim.lib, ...shim.links] : none),
  ];
}

// Formats one captured `console.*` line from an interpreted run, sharing `repl.fsh`'s value printer.
function formatInterpretedLine(
  typing: Ref<Tables["typing"]>,
  line: Ref<OutputLine>,
): string {
  let parts: string[] = [];
  for (const [v, t] of line.args)
    parts.push(shown(typing, v, t, false) ?? display(v, t));
  return parts.join(" ");
}

// Flushes captured interpreter output lines to stdout and stderr in order.
function flushInterpretedOutput(
  typing: Ref<Tables["typing"]>,
  lines: Ref<OutputLine[]>,
): void {
  for (const line of lines) {
    const text = formatInterpretedLine(typing, line);
    if (line.stream === "stderr") console.error(text);
    else console.log(text);
  }
}

// Checks `target` and runs its `main()` directly in the interpreter with no codegen or clang.
// Returns `{ ran: true, code }` when the program finished or failed in the interpreter, or
// `{ ran: false }` when it hit an unsupported construct (unsafe, FFI, sockets, threads, etc.)
// so `fishc run --interpret` can seamlessly fall back to native compilation.
/** @throws {CompileError | Error | IoError} */
function runInterpreted(
  session: Session,
  target: string,
  programArgs: Ref<string[]>,
): { ran: boolean; code: i64 } {
  const start = performance.now();
  let looked: string[] = [];
  let queries = new Queries(target, undefined, new Map<string, string>());
  const kept = queries.checked(session, looked, undefined);
  let { checked, loaded } = kept;
  const src = readFileSync(target, "utf8");
  let mainId: InstanceId | undefined = undefined;
  for (const id of checked.instances)
    if (checked.tables.arenas.instanceOf(id).symbol === "main") mainId = id;
  const warnings = checked.warnings;
  if (mainId === undefined) {
    for (const w of warnings) console.error(painted(w, target, src, "warning"));
    console.error(`fishc run --interpret: '${target}' has no main() to run`);
    return { ran: true, code: 1 };
  }
  const sources = [...loaded.sources];
  let host = new ComptimeHost(checked.tables);
  const outcome = runProgram(host, mainId!, {
    argv: [resolve(target), ...programArgs],
  });
  if (outcome.kind === "fallback") return { ran: false, code: 0 };
  for (const w of warnings) console.error(painted(w, target, src, "warning"));
  flushInterpretedOutput(host.tables.typing, outcome.output);
  reportTimings(host.tables.session, [...FRONT_END, "comptime"], start);
  if (outcome.kind === "exited") return { ran: true, code: outcome.exitCode };
  console.error(
    painted(
      sourced(outcome.error, undefined, sources),
      target,
      src,
      outcome.label,
    ),
  );
  return { ran: true, code: 1 };
}

// The repl's file checked, and each top-level const in `names` computed as a build computes it,
// so one that can't be computed while compiling fails here; gives the last as `console.log`
// prints it, when that is certain, and for a notebook's `cell` only when its type has no richer
// form. With `type`, gives instead the type of the binding named REPL_VALUE, as a diagnostic
// shows it, and with `rich` the statements printing its richer form.
/** @throws {CompileError | Error | IoError} */
function replComputed(
  session: Session,
  file: string,
  names: Ref<string[]>,
  want: "value" | "cell" | "type" | "rich" = "value",
): string | undefined {
  let looked: string[] = [];
  let queries = new Queries(file, undefined, new Map<string, string>());
  const kept = queries.checked(session, looked, undefined);
  let { checked } = kept;
  if (want === "type" || want === "rich") {
    let typed: Type | undefined = undefined;
    for (let i: usize = 1; i <= checked.tables.arenas.instanceCount(); i++) {
      for (const [_node, local] of checked.tables.arenas
        .instanceOf(i as InstanceId)
        .locals.entries()) {
        const l = checked.tables.arenas.localOf(local);
        if (l.name === REPL_VALUE) typed = l.type;
      }
    }
    if (typed === undefined) return undefined;
    return want === "type"
      ? checked.tables.typing.show(typed!)
      : richCode(checked, typed!, RICH_MARK);
  }
  let found: InstanceId[] = [];
  for (const name of names) {
    for (let i: usize = 1; i <= checked.tables.arenas.instanceCount(); i++) {
      const body = bodyOf(
        checked.tables.arenas,
        checked.tables.arenas.instanceOf(i as InstanceId),
      );
      if (body.comptime === "const" && body.name === `const ${name}`)
        found.push(i as InstanceId);
    }
  }
  if (want === "cell" && found.length > 0) {
    const last: Type = checked.tables.arenas.instanceOf(
      found[found.length - 1]!,
    ).returns;
    if (richCode(checked, last, RICH_MARK) !== "") return undefined;
  }
  let host = new ComptimeHost(checked.tables);
  const notes = host.tables.comptimeNotes.length;
  let text: string | undefined = undefined;
  for (const id of found) {
    const value = comptimeBody(host, id);
    text = shown(
      host.tables.typing,
      value,
      host.tables.arenas.instanceOf(id).returns,
      false,
    );
  }
  // Computing it printed, which only running it shows, so it is built and run instead.
  if (host.tables.comptimeNotes.length > notes) return undefined;
  return found.length === names.length ? text : undefined;
}

// An error as the repl prints it: placed in the line just entered when it lies there, and in the
// whole program the line was run as otherwise.
function replError(
  e: Ref<CompileError>,
  source: string,
  at: usize,
  line: string,
): string {
  const end = at + line.length;
  if (e.errors.length > 0 || e.start < at || e.end > end)
    return painted(e, "repl", source);
  let out = new CompileError(e.code, e.message, e.start - at, e.end - at);
  for (const n of e.notes)
    if (n.start >= at && n.end <= end)
      out.notes.push({
        message: n.message,
        start: n.start - at,
        end: n.end - at,
      });
  return painted(out, "repl", line);
}

// What the repl needs to answer a line: what each check's session is made with, the file each line's program is
// written to, beside the working directory's own so its imports resolve, and the binary a line
// that has to run is built as. With `capture`, as a notebook cell runs, what a line prints is kept
// in `out` and `err` rather than written, and the value of the line's last expression in `result`.
// `rich` is the richer form the program printed after the value, and `shows` the statements a
// check of the value's type gave for printing it.
type Repl = {
  locked: boolean;
  timed: boolean;
  checking: boolean;
  file: string;
  binary: string;
  capture: boolean;
  out: string;
  err: string;
  result: string | undefined;
  rich: string;
  shows: string;
};

// Printed between what a captured expression's program printed while computing its value and the
// value itself, and between the value and its richer form.
const VALUE_MARK = "\u001dfishc-value\u001d";
const RICH_MARK = "\u001dfishc-rich\u001d";

function replSay(repl: Mut<Repl>, text: string): void {
  if (repl.capture) repl.out += text + "\n";
  else console.log(text);
}

function replWarn(repl: Mut<Repl>, text: string): void {
  if (repl.capture) repl.err += text + "\n";
  else console.error(text);
}

// What a captured line's program printed, its value split off after VALUE_MARK.
function replPrinted(repl: Mut<Repl>, stdout: string): void {
  const at = stdout.lastIndexOf(VALUE_MARK + "\n");
  if (at < 0) {
    repl.out += stdout;
    return;
  }
  repl.out += stdout.slice(0, at);
  const value = stdout.slice(at + (VALUE_MARK.length as i64) + 1);
  const rich = value.indexOf(RICH_MARK);
  repl.result = (rich < 0 ? value : value.slice(0, rich)).replace(/\n$/, "");
  repl.rich =
    rich < 0
      ? ""
      : value.slice(rich + (RICH_MARK.length as i64)).replace(/\n$/, "");
}

// Checks `above` at the top level, or checks or runs `before`, the line and `after` in `main`
// after the kept bindings, adding to what `main` declares each error the check says it throws.
// Gives "void" for a line that was to be printed and has no value. With `type`, a check prints
// the type of the binding named REPL_VALUE, and with `rich` keeps in `shows` the statements
// printing its richer form.
function replTried(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  above: string,
  before: string,
  line: string,
  after: string,
  awaits: boolean,
  run: boolean,
  want: "value" | "type" | "rich" = "value",
): "done" | "void" | "failed" {
  const priorThrows = [...state.throws];
  let committed = false;
  try {
    for (let attempt = 0; attempt < 8; attempt++) {
      const made = program(state, above, before + line + after, true, awaits);
      try {
        writeFileSync(repl.file, made.source);
        if (run) {
          let looked: string[] = [];
          built(
            sessionWith(repl.locked, repl.timed, repl.checking),
            repl.file,
            repl.binary,
            false,
            "unwind",
            [],
            hostTarget(),
            false,
            false,
            looked,
          );
          if (!repl.capture) {
            const ran = spawnSync(repl.binary, [], {
              stdio: "inherit",
              input: "",
            });
            if ((ran.status ?? 1) !== 0) return "failed";
          } else {
            const ran = spawnSync(repl.binary);
            replPrinted(repl, new TextDecoder().decode(ran.stdout));
            repl.err += new TextDecoder().decode(ran.stderr);
            const code = ran.status ?? 1;
            if (code !== 0) {
              if (repl.err === "")
                repl.err = `the cell's program ended with exit code ${code}\n`;
              return "failed";
            }
          }
        } else {
          const typed = replComputed(
            sessionWith(repl.locked, repl.timed, repl.checking),
            repl.file,
            [],
            want,
          );
          if (want === "rich") repl.shows = typed ?? "";
          else if (typed !== undefined) replSay(repl, typed);
        }
        committed = true;
        return "done";
      } catch (e) {
        if (!(e instanceof CompileError)) {
          replWarn(repl, (e as { message: string }).message);
          return "failed";
        }
        let more: string[] = [];
        if (e.code === "E0602")
          for (const t of thrownBy(e.message))
            if (!state.throws.includes(t)) more.push(t);
        if (more.length > 0) {
          for (const t of more) state.throws.push(t);
          continue;
        }
        const nothing =
          e.code === "E0118" ||
          (e.code === "E0305" &&
            e.message.includes("gives nothing once awaited"));
        if (nothing && before !== "") return "void";
        replWarn(
          repl,
          replError(
            e,
            made.source,
            above !== "" ? made.at : made.at + before.length,
            above !== "" ? above : line,
          ),
        );
        return "failed";
      }
    }
    return "failed";
  } finally {
    if (!committed) state.throws = priorThrows;
  }
}

// Answers one statement of a line; false when it failed, which drops the rest of the line. A
// declaration or binding replaces the kept lines declaring the same names once it checks.
function replEntry(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  entry: Ref<Entry>,
): boolean {
  // Only the last statement's value is a cell's result; an earlier one's is printed.
  const earlier = repl.result;
  if (earlier !== undefined) {
    repl.out += earlier + "\n";
    repl.result = undefined;
    repl.rich = "";
  }
  if (entry.kind === "declaration" || entry.kind === "binding") {
    let trial = without(state, entry.names);
    if (!replKept(repl, trial, entry)) return false;
    state.top = trial.top;
    state.bindings = trial.bindings;
    state.awaits = trial.awaits;
    state.throws = trial.throws;
    return true;
  }
  if (entry.kind === "statement")
    return (
      replTried(repl, state, "", "", entry.text, "", entry.awaits, true) ===
      "done"
    );
  // A pure expression is answered by the interpreter that computes top-level consts, with no
  // build; anything else, or a value whose printed form isn't certain, is built and run.
  if (!entry.awaits) {
    try {
      writeFileSync(
        repl.file,
        program(
          state,
          `const ${REPL_VALUE} = ${entry.text}\n;`,
          "",
          false,
          false,
        ).source,
      );
      const text = replComputed(
        sessionWith(repl.locked, repl.timed, repl.checking),
        repl.file,
        [REPL_VALUE],
        repl.capture ? "cell" : "value",
      );
      if (text !== undefined) {
        if (repl.capture) repl.result = text;
        else console.log(text);
        return true;
      }
    } catch (_e) {}
  }
  // An awaited value is named first, since an await can't sit inside the call that prints it, and
  // so is a captured one, so what computing it prints comes before VALUE_MARK.
  const named = entry.awaits || repl.capture;
  const before = named ? `const ${REPL_VALUE} = ` : "console.log(";
  const mark = repl.capture
    ? `console.log(${JSON.stringify(VALUE_MARK)});\n`
    : "";
  const after = named
    ? `\n;\n${mark}console.log(${REPL_VALUE});${replShows(repl, state, entry)}`
    : "\n);";
  const printed = replTried(
    repl,
    state,
    "",
    before,
    entry.text,
    after,
    entry.awaits,
    true,
  );
  if (printed !== "void") return printed === "done";
  return (
    replTried(repl, state, "", "", entry.text, "\n;", entry.awaits, true) ===
    "done"
  );
}

// The statements printing a captured expression's richer form, by its type, from a check of the
// line with its value bound; empty when its type has none or the check fails, which the build
// then reports.
function replShows(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  entry: Ref<Entry>,
): string {
  if (!repl.capture) return "";
  const err = repl.err;
  repl.shows = "";
  const checked = replTried(
    repl,
    state,
    "",
    `const ${REPL_VALUE} = `,
    entry.text,
    "\n;",
    entry.awaits,
    false,
    "rich",
  );
  repl.err = err;
  return checked === "done" && repl.shows !== "" ? "\n" + repl.shows : "";
}

// Keeps a declaration or binding in `state` once it checks there.
function replKept(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  entry: Ref<Entry>,
): boolean {
  if (entry.kind === "declaration") {
    if (replTried(repl, state, entry.text, "", "", "", false, false) !== "done")
      return false;
    state.top.push(entry.text);
    return true;
  }
  // A const that can be computed while compiling stands at the top level, where the functions
  // declared after it see it; any other binding runs again inside main before each later line.
  if (entry.constant && !entry.awaits && entry.names.length > 0) {
    try {
      writeFileSync(
        repl.file,
        program(state, entry.text, "", true, false).source,
      );
      replComputed(
        sessionWith(repl.locked, repl.timed, repl.checking),
        repl.file,
        entry.names,
      );
      state.top.push(entry.text);
      return true;
    } catch (_e) {}
  }
  if (
    replTried(repl, state, "", "", entry.text, "", entry.awaits, false) !==
    "done"
  )
    return false;
  state.bindings.push(entry.text);
  if (entry.awaits) state.awaits = true;
  return true;
}

// Loads a `.fsh` file into `state` atomically: parses it, skips its `main`, validates its
// top-level declarations (and pure top-level constants) together so forward references and mutual
// recursion work, then runs any remaining statements against a trial copy of `state`. Only when
// every entry succeeds is `state` updated.
function replLoad(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  argument: string,
): void {
  let text = "";
  try {
    text = readFileSync(argument, "utf8");
    const list = loadEntries(
      text,
      dirname(resolve(argument)),
      dirname(resolve(repl.file)),
    );
    let decls: Entry[] = [];
    let topConsts: Entry[] = [];
    let rest: Entry[] = [];
    for (const e of list) {
      if (e.kind === "declaration") decls.push(e.clone());
      else if (
        e.kind === "binding" &&
        e.constant &&
        !e.awaits &&
        e.names.length > 0
      )
        topConsts.push(e.clone());
      else rest.push(e.clone());
    }
    let trial: ReplState = {
      top: [...state.top],
      bindings: [...state.bindings],
      awaits: state.awaits,
      throws: [...state.throws],
    };
    let constsAtTop = false;
    if (topConsts.length > 0) {
      let combined: Entry[] = [];
      for (const d of decls) combined.push(d.clone());
      for (const c of topConsts) combined.push(c.clone());
      let candidate = mergeTop(trial, combined);
      let constNames: string[] = [];
      for (const c of topConsts) for (const n of c.names) constNames.push(n);
      try {
        writeFileSync(
          repl.file,
          program(candidate, "", "", true, false).source,
        );
        replComputed(
          sessionWith(repl.locked, repl.timed, repl.checking),
          repl.file,
          constNames,
        );
        trial = candidate;
        constsAtTop = true;
      } catch (_e) {}
    }
    if (!constsAtTop) {
      if (decls.length > 0) {
        trial = mergeTop(trial, decls);
        if (replTried(repl, trial, "", "", "", "", false, false) !== "done")
          return;
      }
      for (const e of list)
        if (e.kind !== "declaration" && !replEntry(repl, trial, e)) return;
    } else {
      for (const e of rest) if (!replEntry(repl, trial, e)) return;
    }
    state.top = trial.top;
    state.bindings = trial.bindings;
    state.awaits = trial.awaits;
    state.throws = trial.throws;
  } catch (e) {
    replWarn(
      repl,
      e instanceof CompileError
        ? painted(e, argument, text)
        : (e as { message: string }).message,
    );
  }
}

// Answers one of the repl's own commands.
function replCommand(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  name: string,
  argument: string,
): void {
  if (name === "help") {
    for (const c of COMMANDS) replSay(repl, `${c.usage.padEnd(14)}${c.does}`);
    return;
  }
  if (name === "state") {
    for (const t of state.top) replSay(repl, t);
    for (const b of state.bindings) replSay(repl, b);
    return;
  }
  if (name === "reset") {
    state.top = [];
    state.bindings = [];
    state.awaits = false;
    state.throws = [];
    return;
  }
  if (name !== "type" && name !== "load" && name !== "save") {
    replWarn(repl, `'.${name}' is not a repl command; .help lists them`);
    return;
  }
  if (argument === "") {
    replWarn(
      repl,
      `.${name} needs ${name === "type" ? "an expression" : "a file"}`,
    );
    return;
  }
  if (name === "save") {
    try {
      writeFileSync(argument, savedProgram(state));
    } catch (e) {
      replWarn(repl, (e as { message: string }).message);
    }
    return;
  }
  if (name === "load") {
    replLoad(repl, state, argument);
    return;
  }
  try {
    const expr = typeExpression(argument);
    if (expr === undefined) {
      replWarn(repl, ".type takes one expression");
      return;
    }
    // Check against a copy of `state` so `.type` never mutates `state.throws` or anything else.
    let trial: ReplState = {
      top: [...state.top],
      bindings: [...state.bindings],
      awaits: state.awaits,
      throws: [...state.throws],
    };
    // A `let`, so the type widens as a binding's would.
    const shownType = replTried(
      repl,
      trial,
      "",
      `let ${REPL_VALUE} = `,
      expr.text,
      ";",
      expr.awaits,
      false,
      "type",
    );
    if (shownType === "void") replSay(repl, "void");
  } catch (e) {
    replWarn(
      repl,
      e instanceof CompileError
        ? painted(e, "repl", argument)
        : (e as { message: string }).message,
    );
  }
}

// Answers what was typed or a notebook cell holds: one of the repl's commands, or Fish, a
// statement at a time until one fails. False when something failed.
function replAnswer(
  repl: Mut<Repl>,
  state: Mut<ReplState>,
  text: string,
): boolean {
  const asked = command(text);
  if (asked !== undefined) {
    const before = repl.err;
    replCommand(repl, state, asked.name, asked.argument);
    return repl.err === before;
  }
  try {
    for (const entry of entries(text))
      if (!replEntry(repl, state, entry)) return false;
    return true;
  } catch (e) {
    replWarn(
      repl,
      e instanceof CompileError
        ? painted(e, "repl", text)
        : (e as { message: string }).message,
    );
    return false;
  }
}

// `fishc repl`: reads lines until input ends or `.exit`, keeping declarations and bindings, edited
// with history on a terminal.
/** @throws {IoError} */
function runRepl(locked: boolean, timed: boolean, checking: boolean): never {
  const scratch = scratchDir("fishc-repl-");
  let repl: Repl = {
    locked,
    timed,
    checking,
    file: join(process.cwd(), `.fishc-repl-${Date.now()}.fsh`),
    binary: join(scratch, "line"),
    capture: false,
    out: "",
    err: "",
    result: undefined,
    rich: "",
    shows: "",
  };
  let state: ReplState = { top: [], bindings: [], awaits: false, throws: [] };
  // An interrupt is how a repl is usually left, and it would leave the line's file behind.
  const file = repl.file;
  process.on("SIGINT", () => {
    try {
      rmSync(file, { force: true });
      rmSync(scratch, { recursive: true, force: true });
    } catch (_e) {}
    process.exit(130);
  });
  let reader = new LineReader();
  try {
    while (true) {
      const first = reader.read("fish>");
      if (first === null) break;
      let text: string = first;
      while (!complete(text)) {
        const more = reader.read("....>");
        if (more === null || more === "") break;
        text += "\n" + more;
      }
      if (text.trim() === ".exit") break;
      replAnswer(repl, state, text);
    }
  } finally {
    rmSync(repl.file, { force: true });
    rmSync(scratch, { recursive: true, force: true });
  }
  return process.exit(0);
}

// A cell's code as `main`'s body after the session's bindings, which completion and inspection
// check, and where the code starts in it.
function replCell(
  state: Ref<ReplState>,
  code: string,
): { source: string; at: usize } {
  return program(state, "", code, true, true);
}

// What completes the word before a cell's cursor: after a `.`, the members the language server
// offers there; otherwise the names the session keeps that start with it.
/** @throws {JsonError} */
function replCompletion(
  repl: Mut<Repl>,
  state: Ref<ReplState>,
  content: string,
): string {
  const asked = cursorOf(content);
  const code = asked.code;
  let start = asked.at;
  while (start > 0 && /[\w$#]/.test(code.charAt((start - 1) as i64))) start--;
  const typed = code.slice(start as i64, asked.at as i64);
  let found: string[] = [];
  if (start > 0 && code.charAt((start - 1) as i64) === ".") {
    const cell = replCell(state, code);
    let last: Completed[] = [];
    const held: Held[] = [];
    let importable = new Importable();
    try {
      const offered = members(
        sessionWith(repl.locked, repl.timed, repl.checking),
        repl.file,
        cell.source,
        cell.at + asked.at,
        new Map<string, string>(),
        last,
        held,
        importable,
      );
      const items = JSON.parse<{ items: { label: string }[] }>(offered).items;
      for (const item of items) found.push(item.label);
    } catch (_e) {}
  } else if (typed !== "") {
    for (const kept of [...state.top, ...state.bindings]) {
      try {
        for (const e of entries(kept)) for (const n of e.names) found.push(n);
      } catch (_e) {}
    }
  }
  let matches: string[] = [];
  for (const name of found)
    if (name.startsWith(typed) && !matches.includes(name)) matches.push(name);
  matches.sort();
  return completion(code, matches, start, asked.at);
}

// The type of what is at a cell's cursor, as hovering names it, when the cell checks.
/** @throws {JsonError} */
function replInspected(
  repl: Mut<Repl>,
  state: Ref<ReplState>,
  content: string,
): string | undefined {
  const asked = cursorOf(content);
  const cell = replCell(state, asked.code);
  let open = new Map<string, string>();
  open.set(repl.file, cell.source);
  try {
    let looked: string[] = [];
    const made = new Queries(repl.file, undefined, open, true).checked(
      sessionWith(repl.locked, repl.timed, repl.checking),
      looked,
      undefined,
    );
    const index = new Index(
      made.checked,
      made.loaded.modules,
      made.loaded.sources,
    );
    return typedText(made.checked, index, cell.at + asked.at);
  } catch (_e) {
    return undefined;
  }
}

// `fishc jupyter <connection-file>`: a Jupyter kernel whose cells are answered as the repl answers
// lines, keeping declarations and bindings from one cell to the next.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function runJupyter(
  path: string,
  locked: boolean,
  timed: boolean,
  checking: boolean,
): Promise<never> {
  const connection = readConnection(path);
  let kernel = await Kernel.open(connection);
  const scratch = scratchDir("fishc-jupyter-");
  let repl: Repl = {
    locked,
    timed,
    checking,
    file: join(process.cwd(), `.fishc-jupyter-${Date.now()}.fsh`),
    binary: join(scratch, "cell"),
    capture: true,
    out: "",
    err: "",
    result: undefined,
    rich: "",
    shows: "",
  };
  let state: ReplState = { top: [], bindings: [], awaits: false, throws: [] };
  // Jupyter interrupts by signalling the kernel's process group: the program a cell runs stops,
  // and the kernel keeps its session.
  process.on("SIGINT", () => {});
  let count: i64 = 0;
  while (true) {
    const request = await kernel.requests.receive();
    if (request === null) break;
    const message: Ref<Message> = request.message;
    await kernel.publish(message, "status", `{"execution_state":"busy"}`);
    if (message.type === "execute_request") {
      const asked = executeOf(message.content);
      if (asked.storeHistory) count++;
      if (!asked.silent)
        await kernel.publish(
          message,
          "execute_input",
          `{"code":${JSON.stringify(asked.code)},"execution_count":${count}}`,
        );
      repl.out = "";
      repl.err = "";
      repl.result = undefined;
      repl.rich = "";
      const ok = replAnswer(repl, state, asked.code);
      const said: [string, string][] = [
        ["stdout", repl.out],
        ["stderr", ok ? repl.err : ""],
      ];
      for (const [name, text] of said)
        if (text !== "" && !asked.silent)
          await kernel.publish(
            message,
            "stream",
            `{"name":"${name}","text":${JSON.stringify(text)}}`,
          );
      const result = repl.result;
      if (!ok) {
        if (!asked.silent)
          await kernel.publish(message, "error", `{${failure(repl.err)}}`);
        await kernel.reply(
          request,
          "execute_reply",
          `{"status":"error","execution_count":${count},${failure(repl.err)}}`,
        );
      } else {
        if (result !== undefined && !asked.silent)
          await kernel.publish(
            message,
            "execute_result",
            `{"execution_count":${count},"data":${displayed(result, repl.rich)},"metadata":{}}`,
          );
        await kernel.reply(
          request,
          "execute_reply",
          `{"status":"ok","execution_count":${count},"user_expressions":{},"payload":[]}`,
        );
      }
    } else if (message.type === "complete_request")
      await kernel.reply(
        request,
        "complete_reply",
        replCompletion(repl, state, message.content),
      );
    else if (message.type === "inspect_request")
      await kernel.reply(
        request,
        "inspect_reply",
        inspection(replInspected(repl, state, message.content)),
      );
    else {
      const code =
        message.type === "is_complete_request"
          ? JSON.parse<{ code: string }>(message.content).code
          : "";
      const answer = answered(
        message.type,
        message.content,
        VERSION,
        complete(code),
      );
      if (answer !== undefined)
        await kernel.reply(request, answer.type, answer.content);
    }
    await kernel.publish(message, "status", `{"execution_state":"idle"}`);
    if (message.type === "shutdown_request") break;
  }
  rmSync(repl.file, { force: true });
  rmSync(scratch, { recursive: true, force: true });
  return process.exit(0);
}

function fail(message: string): never {
  console.error(message);
  return process.exit(2);
}

// A program file's name without its `.fsh` or `.ts` extension, as its outputs are named.
function stem(file: string): string {
  return basename(file).replace(/\.(fsh|ts)$/, "");
}

// The commands that run in every member at a workspace's root, and those `-p` can aim.
const ACROSS = new Set(["build", "check", "test", "fmt"]);
const AIMED = new Set([
  "build",
  "check",
  "test",
  "fmt",
  "add",
  "remove",
  "publish",
]);

// fishc's own arguments without the `-p <name>` they were given in any of its spellings, and with
// `-p <member>` first, for fishc run again in that member's directory.
function aimedAt(member: string): string[] {
  let out = ["-p", member];
  let ended = false;
  const given = Bun.argv.slice(2);
  for (let i: usize = 0; i < given.length; i++) {
    const a = given[i]!;
    if (!ended && (a === "-p" || a === "--package")) i++;
    else if (
      !ended &&
      ((a.startsWith("-p") && a !== "-p") || a.startsWith("--package="))
    )
      continue;
    else {
      if (a === "--") ended = true;
      out.push(a);
    }
  }
  return out;
}

// Runs fishc again in a member's directory, aimed at it, and gives its exit code.
function inMember(member: Ref<Member>): i64 {
  const run = spawnSync(process.execPath, aimedAt(member.name), {
    cwd: member.dir,
    stdio: "inherit",
  });
  return run.status ?? 1;
}

// Whether a member is only a library, with a lib and no entry: build and check across a workspace
// pass over it, as the members importing it check it. A manifest that doesn't read isn't passed
// over, so its own run reports it.
function libraryOnly(member: Ref<Member>): boolean {
  try {
    const m = loadManifest(join(member.dir, MANIFEST));
    return (
      !existsSync(join(member.dir, m.entry)) &&
      existsSync(join(member.dir, m.lib))
    );
  } catch (_e) {
    return false;
  }
}

// `-p <name>` runs the command in that member of the workspace around the working directory, and
// build, check, test and fmt at a workspace's root, with no file or path, run in every member, each
// after a line naming it. Returns when the command runs here, as it would with no workspace.
/** @throws {IoError} */
function throughWorkspace(
  command: string | undefined,
  chosen: string | undefined,
  given: boolean,
  out: boolean,
): void {
  const across = command !== undefined && ACROSS.has(command!);
  if (chosen === undefined && !across) return;
  const shown = command ?? "";
  if (chosen !== undefined && !(command !== undefined && AIMED.has(command!)))
    fail(
      `fishc ${shown}: '-p' chooses a workspace member for build, check, test, fmt, add, remove and publish`,
    );
  if (chosen !== undefined && given)
    fail(
      `fishc ${shown}: '-p' chooses the member to run in; give a file or path, or '-p', not both`,
    );
  const here = realpathSync(process.cwd());
  let ws: Workspace | undefined = undefined;
  try {
    ws = workspaceAbove(here);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    console.error(
      painted(
        e,
        e.sources.length > 0 ? e.sources[0]!.file : MANIFEST,
        e.sources.length > 0 ? e.sources[0]!.src : "",
      ),
    );
    process.exit(1);
  }
  if (chosen !== undefined) {
    if (ws === undefined)
      fail(
        `fishc ${shown}: '-p' chooses a member of a workspace, and there is no [workspace] here or above`,
      );
    const member =
      ws!.members.find((m) => m.name === chosen) ??
      fail(
        `fishc ${shown}: the workspace has no member '${chosen!}'; it has ${ws!.members.map((m) => m.name).join(", ")}`,
      );
    if (member.dir === here) return;
    process.exit(inMember(member));
  }
  // Only at the root itself: inside a member, or a package on its own, the command is that one's.
  const found = findManifest(here);
  if (
    ws === undefined ||
    given ||
    found === undefined ||
    realpathSync(found!) !== ws!.file
  )
    return;
  if (out)
    fail(
      `fishc ${shown}: '-o' names one output, and a workspace's root runs every member; choose one with -p <name>`,
    );
  let failed: string[] = [];
  let code = 0;
  for (const m of ws!.members) {
    if ((command === "build" || command === "check") && libraryOnly(m)) {
      console.error(
        `==> ${m.name}: a library with no entry, checked by the members that import it`,
      );
      refreshImports(m.dir);
      continue;
    }
    console.error(`==> ${m.name}`);
    const ran = inMember(m);
    if (ran !== 0) {
      failed.push(m.name);
      if (code === 0) code = ran;
    }
  }
  if (failed.length > 0)
    console.error(
      `fishc ${shown}: ${failed.length} of ${ws!.members.length} members failed: ${failed.join(", ")}`,
    );
  process.exit(code);
}

// `fishc explain-borrows`: prints `file` with its moves, loans and ownership errors under the
// lines they are on, or just the function `only` names. Any other error is printed as
// `fishc check` prints it.
/** @throws {Error | IoError} */
function explainFile(
  file: string,
  only: string | undefined,
  lines: string | undefined,
  format: "text" | "json" | "html",
): never {
  let src = "";
  let range: { start: usize; end: usize } | undefined = undefined;
  try {
    src = readFileSync(file, "utf8");
    if (lines !== undefined) {
      const parts = /^(\d+)(?:-(\d+))?$/.exec(lines!);
      if (parts === null)
        fail(
          `fishc explain-borrows: '--line ${lines!}' isn't a line or a range of lines; give one as in --line 12 or --line 3-7`,
        );
      const first = (parseInt(parts![1]!) ?? 0) as usize;
      const found = lineRange(
        src,
        first,
        parts![2] === undefined
          ? first
          : ((parseInt(parts![2]!) ?? 0) as usize),
      );
      if (typeof found === "string") fail(`fishc explain-borrows: ${found}`);
      else range = found;
    }
    if (only !== undefined) {
      const functions = functionsIn(parse(src, { last: 0 }));
      const found = functions.find((f) => f.name === only);
      if (found === undefined)
        fail(
          `fishc explain-borrows: '${file}' has no function '${only}'; it has ${functions.length === 0 ? "none" : functions.map((f) => f.name).join(", ")}`,
        );
      else range = { start: found.start, end: found.end };
    }
  } catch (e) {
    if (!(e instanceof CompileError))
      fail(
        `fishc explain-borrows: can't read '${file}': ${(e as { message: string }).message}`,
      );
    else console.error(painted(e, file, src));
    process.exit(1);
  }
  try {
    const made = explainChecked(
      sessionWith(false, false, true),
      file,
      file,
      src,
      new Map<string, string>(),
      range,
      format,
    );
    if (made.error !== undefined) {
      console.error(painted(made.error!, file, src));
      process.exit(1);
    }
    console.log(made.text);
  } catch (e) {
    console.error((e as { message: string }).message);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc ownership-diff`: the entry `named` (or the package's) checked as it is at each of two
// revisions, each checked out apart under the temporary directory, and what changed in its
// ownership printed. Either revision failing to check is printed as `fishc check` prints it.
/** @throws {Error | IoError} */
function ownershipDiff(
  base: string,
  head: string,
  named: string | undefined,
  json: boolean,
): never {
  const entry = resolve(entryOf(named, "ownership-diff"));
  if (!existsSync(entry))
    fail(
      `fishc ownership-diff: there's no '${entry}' to check; give the program's .fsh file`,
    );
  const top = git(dirname(entry), "rev-parse", "--show-toplevel");
  if (top.status !== 0)
    fail(
      `fishc ownership-diff: '${entry}' isn't in a git repository; it compares two of a repository's commits`,
    );
  const root = realpathSync(new TextDecoder().decode(top.stdout).trim());
  const within = relative(root, realpathSync(entry));
  let seen: Map<string, Owned>[] = [];
  for (const rev of [base, head]) {
    const dir = scratchDir("fishc-ownership-");
    const added = git(
      root,
      "worktree",
      "add",
      "--detach",
      "--quiet",
      dir,
      `${rev}^{commit}`,
    );
    let failed: string | undefined = undefined;
    if (added.status !== 0)
      failed = `fishc ownership-diff: can't check out '${rev}': ${firstLine(new TextDecoder().decode(added.stderr))}`;
    else {
      const file = join(dir, within);
      try {
        if (!existsSync(file))
          failed = `fishc ownership-diff: '${within}' isn't in '${rev}'`;
        else {
          let session = sessionWith(false, false, true);
          session.borrows = [];
          let looked: string[] = [];
          seen.push(
            ownershipOf(
              new Queries(file, undefined, new Map<string, string>()).checked(
                session,
                looked,
                undefined,
              ),
            ),
          );
        }
      } catch (e) {
        if (e instanceof CompileError)
          failed = `fishc ownership-diff: '${rev}' doesn't check:\n${formatError(e, within, readFileSync(file, "utf8"), "error", false)}`;
        else
          failed = `fishc ownership-diff: checking '${rev}' failed: ${(e as { message: string }).message}`;
      }
    }
    git(root, "worktree", "remove", "--force", dir);
    rmSync(dir, { recursive: true, force: true });
    if (failed !== undefined) {
      console.error(failed!);
      process.exit(1);
    }
  }
  const changes = ownershipChanges(seen[0]!, seen[1]!);
  console.log(
    json ? changesJson(changes, base, head) : changesText(changes, base, head),
  );
  return process.exit(0);
}

// `fishc explore`'s code for `file`: the IR codegen makes with its `-g` marks, and the host
// assembly clang makes of it with its line tables, both kept to the file's own functions.
/** @throws {CompileError | Error | IoError | JsonError} */
function exploredCode(file: string, src: string, release: boolean): Explored {
  let compilation = newCompilation(plain(sessionWith(false, false)));
  compilation.session.build = buildFor(
    compilation.session.build,
    undefined,
    release,
  );
  let looked: string[] = [];
  let made = checkedSource(compilation, file, src, false, looked);
  const sources = [...made.loaded.sources];
  const names = copyNames(made.checked.tables.names);
  const done = codegenSourced(
    made.checked,
    { src, file, release, panic: "unwind", sources: [...sources], debug: true },
    names,
    made.loaded.sources,
  );
  const marked = bundled(done.ir, done.defines.marks, made.loaded).join("\n");
  const platform = resolveTarget(undefined, undefined);
  const lined = withDebugInfo(marked, src, file, sources, release);
  const ran = spawnSync(
    platform.cc ?? "clang",
    [
      ...platform.compile,
      "-S",
      "-x",
      "ir",
      "-",
      "-o",
      "-",
      "-g",
      "-funwind-tables",
      ...optimization(release, platform),
    ],
    { input: lined },
  );
  if (ran.status !== 0)
    throw new Error(`clang failed:\n${new TextDecoder().decode(ran.stderr)}`);
  const ir = exploredIr(marked, src.length as usize);
  return {
    ir: ir.lines,
    drops: ir.drops,
    asm: exploredAsm(
      new TextDecoder().decode(ran.stdout),
      file,
      src,
      ir.symbols,
    ),
  };
}

// `fishc explore`: `file`'s page, written to `out` or served on `port`. A program with ownership
// errors gets its page with them marked and no code; any other error is printed as `fishc check`
// prints it.
/** @throws {Error | IoError} */
function exploreFile(
  file: string,
  port: string,
  out: string | undefined,
  release: boolean,
): never {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc explore: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let borrows = "";
  try {
    const made = explainChecked(
      sessionWith(false, false, true),
      file,
      file,
      src,
      new Map<string, string>(),
      undefined,
      "json",
    );
    if (made.error !== undefined) {
      console.error(painted(made.error!, file, src));
      process.exit(1);
    }
    borrows = made.text;
  } catch (e) {
    console.error((e as { message: string }).message);
    process.exit(1);
  }
  let code: Explored = { ir: [], asm: [], drops: [] };
  let note = "";
  try {
    code = exploredCode(file, src, release);
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else fail(`fishc explore: ${(e as { message: string }).message}`);
    note = "no code: the program has ownership errors, marked on the source";
  }
  const page = explorePage(src, file, borrows, code, note);
  if (out !== undefined) {
    try {
      writeFileSync(out!, page);
    } catch (e) {
      fail(
        `fishc explore: can't write '${out!}': ${(e as { message: string }).message}`,
      );
    }
    return process.exit(0);
  }
  return process.exit(
    runScript(exploreServer(), [explorePagePath(page), port]),
  );
}

// `fishc bind c`: a header's bindings written to `out`, or printed, and what was left out listed
// on stderr.
function bindFile(
  header: string,
  out: string | undefined,
  flags: string[],
): never {
  try {
    writeBound(bindHeader(header, process.env.CC ?? "clang", flags), out);
  } catch (e) {
    fail(
      `fishc bind: ${e instanceof Error ? e.message : (e as { message: string }).message}`,
    );
  }
  return process.exit(0);
}

// `fishc port --from-c`: the C file's port written to `out` or printed, the functions it leaves
// out and its pointer suggestions on stderr, then with `compare` the C file's tests run against
// both builds.
function portFromC(
  file: string,
  out: string | undefined,
  compare: string | undefined,
  flags: string[],
): never {
  const cc = process.env.CC ?? "clang";
  try {
    const port = portCFile(file, cc, flags.clone());
    if (out === undefined && compare === undefined)
      process.stdout.write(port.source);
    else if (out !== undefined) writeFileSync(out!, port.source);
    for (const line of portNotes(port)) console.error(line);
    if (compare !== undefined)
      process.exit(compareC(file, compare!, port, cc, flags));
  } catch (e) {
    fail(
      `fishc port: ${e instanceof Error ? e.message : (e as { message: string }).message}`,
    );
  }
  return process.exit(0);
}

// `fishc bind rust`: the bindings of a crate the package in the current directory, or one above
// it, lists under [rust-dependencies], written to `out` or printed.
function bindRust(crate: string, out: string | undefined): never {
  const found =
    findManifest(process.cwd()) ??
    fail(
      `fishc bind rust: no ${MANIFEST} here or in any directory above; list '${crate}' under [rust-dependencies] in a package's ${MANIFEST}`,
    );
  try {
    const manifest = loadManifest(found!);
    let dependency: RustDependency | undefined = undefined;
    if (manifest.rustDependencies !== undefined)
      for (const d of manifest.rustDependencies!)
        if (dependency === undefined && d.name === crate) dependency = { ...d };
    if (dependency === undefined)
      fail(
        `fishc bind rust: '${crate}' isn't under [rust-dependencies] in ${found!}; add it with 'fishc add --rust ${crate}' or by hand`,
      );
    writeBound(bindCrate(dependency!, manifest.dir), out);
  } catch (e) {
    fail(
      `fishc bind rust: ${e instanceof Error ? e.message : (e as { message: string }).message}`,
    );
  }
  return process.exit(0);
}

// Bindings written to `out`, or printed, and what was left out listed on stderr.
/** @throws {IoError} */
function writeBound(bound: Bound, out: string | undefined): void {
  if (out === undefined) process.stdout.write(bound.source);
  else writeFileSync(out!, bound.source);
  for (const line of bound.skipped) console.error(`skipped ${line}`);
}

// What `fishc openapi`'s flags ask of its document.
type OpenapiFlags = {
  pretty: boolean;
  strict: boolean;
  title?: string;
  version?: string;
};

// `fishc openapi`: prints the OpenAPI document of the routes `file`'s program adds to std's
// routers, or writes it to `out`, and names on stderr each route the document leaves out. Its
// title and version are the package's, or the file's name and 0.0.0 for a file in no package,
// unless `asked` gives them. The document is compact JSON unless `asked.pretty`; with
// `asked.strict`, a route left out makes it exit 1 once the document is written.
// With `client`, `fishc client`: the TypeScript client of the same routes in its place. With
// `baseline`, the changes from that saved document that break its clients are printed in place of
// the document, and any makes the exit code 1.
/** @throws {Error | IoError} */
function openapiFile(
  file: string,
  out: string | undefined,
  client = false,
  asked: OpenapiFlags = { pretty: true, strict: false },
  baseline?: string,
): never {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc ${client ? "client" : "openapi"}: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let saved = "";
  if (baseline !== undefined) {
    try {
      saved = readFileSync(baseline!, "utf8");
    } catch (e) {
      fail(
        `fishc openapi: can't read '${baseline!}': ${(e as { message: string }).message}`,
      );
    }
  }
  let title = basename(file);
  let version = "0.0.0";
  const manifest = findManifest(dirname(resolve(file)));
  if (manifest !== undefined) {
    try {
      const pkg = loadManifest(manifest!);
      title = pkg.name;
      version = pkg.version;
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      console.error(
        painted(
          e,
          relative(process.cwd(), manifest!),
          readFileSync(manifest!, "utf8"),
        ),
      );
      process.exit(1);
    }
  }
  try {
    let looked: string[] = [];
    let queries = new Queries(file, undefined, new Map<string, string>());
    // A check read back from the cache would hold no routes.
    const kept = queries.checked(
      sessionWith(false, false, true),
      looked,
      undefined,
    );
    let text: string;
    let left: LeftOut[];
    let opaque: OpaqueMiddleware[] = [];
    let changes: string[] = [];
    if (client) {
      const made = clientOf(kept.checked.tables, basename(file));
      text = made.code.trimEnd();
      left = made.left;
    } else {
      const made = openapiOf(
        kept.checked.tables,
        asked.title ?? title,
        asked.version ?? version,
      );
      text = asked.pretty ? indented(made.document) : made.document;
      left = made.left;
      opaque = made.opaque;
      if (baseline !== undefined) {
        try {
          changes = breakingChanges(saved, made.document);
        } catch (e) {
          fail(
            `fishc openapi: '${baseline!}' isn't JSON: ${(e as { message: string }).message}`,
          );
        }
      }
    }
    for (const l of left) {
      const skipped = sourced(
        leftOutWarning(l, client),
        undefined,
        kept.loaded.sources,
      );
      console.error(painted(skipped, file, src, "warning"));
    }
    for (const o of opaque) {
      const note = sourced(
        opaqueAuthWarning(o),
        undefined,
        kept.loaded.sources,
      );
      console.error(painted(note, file, src, "warning"));
    }
    if (out !== undefined) writeFileSync(out!, `${text}\n`);
    if (baseline === undefined) {
      if (out === undefined) console.log(text);
    } else if (changes.length === 0)
      console.log(`no breaking changes from ${baseline!}`);
    else {
      for (const c of changes) console.log(c);
      process.exit(1);
    }
    if (asked.strict && left.length > 0) {
      console.error(
        `fishc openapi: --strict: ${left.length} route${left.length === 1 ? " is" : "s are"} left out of the document`,
      );
      process.exit(1);
    }
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    process.exit(1);
  }
  return process.exit(0);
}

// Loads an OpenAPI document from either a Fish source file (`.fsh`, extracting its checked
// routes) or a JSON/YAML OpenAPI document file.
function loadOpenapiInput(
  file: string,
): { doc: Json; warnings: string[] } | { code: i64; err: string } {
  let raw: string;
  try {
    raw = readFileSync(file, "utf8");
  } catch (e) {
    return {
      code: 2,
      err: `fishc openapi diff: can't read '${file}': ${(e as { message: string }).message}`,
    };
  }
  if (/\.fsh$/i.test(file)) {
    let title = basename(file);
    let version = "0.0.0";
    const manifest = findManifest(dirname(resolve(file)));
    if (manifest !== undefined) {
      try {
        const pkg = loadManifest(manifest!);
        title = pkg.name;
        version = pkg.version;
      } catch (e) {
        if (!(e instanceof CompileError)) {
          return {
            code: 1,
            err: (e as { message: string }).message,
          };
        }
        let manifestSrc = "";
        try {
          manifestSrc = readFileSync(manifest!, "utf8");
        } catch (_io) {}
        return {
          code: 1,
          err: painted(e, relative(process.cwd(), manifest!), manifestSrc),
        };
      }
    }
    try {
      let looked: string[] = [];
      let queries = new Queries(file, undefined, new Map<string, string>());
      const kept = queries.checked(
        sessionWith(false, false, true),
        looked,
        undefined,
      );
      const made = openapiOf(kept.checked.tables, title, version);
      let warnings: string[] = [];
      for (const l of made.left) {
        const skipped = sourced(
          leftOutWarning(l, false),
          undefined,
          kept.loaded.sources,
        );
        warnings.push(painted(skipped, file, raw, "warning"));
      }
      for (const o of made.opaque) {
        const note = sourced(
          opaqueAuthWarning(o),
          undefined,
          kept.loaded.sources,
        );
        warnings.push(painted(note, file, raw, "warning"));
      }
      return { doc: JSON.parse(made.document), warnings };
    } catch (e) {
      if (e instanceof CompileError) {
        return { code: 1, err: painted(e, file, raw) };
      }
      return { code: 1, err: (e as { message: string }).message };
    }
  }
  try {
    const doc = /\.ya?ml$/i.test(file) ? parseYaml(raw) : JSON.parse(raw);
    return { doc, warnings: [] };
  } catch (e) {
    return {
      code: 2,
      err: `fishc openapi diff: '${file}' isn't ${/\.ya?ml$/i.test(file) ? "YAML" : "JSON"}: ${(e as { message: string }).message}`,
    };
  }
}

// Runs `fishc openapi diff <oldPath> <newPath> [--json]` and returns its exit code, stdout, and
// stderr so both the CLI entry point and unit tests exercise the exact same code path.
export function runOpenapiDiff(
  oldPath: string,
  newPath: string,
  json: boolean,
): { code: i64; out: string; err: string } {
  const loadedOld = loadOpenapiInput(oldPath);
  if ("err" in loadedOld)
    return { code: loadedOld.code, out: "", err: loadedOld.err };
  const loadedNew = loadOpenapiInput(newPath);
  if ("err" in loadedNew)
    return { code: loadedNew.code, out: "", err: loadedNew.err };
  let warnings: string[] = [];
  for (const w of loadedOld.warnings) warnings.push(w);
  for (const w of loadedNew.warnings) warnings.push(w);
  const diff = diffOpenapiDocs(loadedOld.doc, loadedNew.doc);
  const out = json
    ? openapiDiffJson(diff)
    : formatOpenapiDiff(diff, oldPath, newPath);
  return {
    code: diff.breaking.length > 0 ? 1 : 0,
    out,
    err: warnings.join("\n"),
  };
}

// `fishc openapi diff`: reports breaking and non-breaking changes between two OpenAPI documents,
// or between a Fish program's routes and an OpenAPI document, exiting 1 when any breaking change
// is found.
function openapiDiff(oldPath: string, newPath: string, json: boolean): never {
  const res = runOpenapiDiff(oldPath, newPath, json);
  if (res.err !== "") console.error(res.err);
  if (res.out !== "") console.log(res.out);
  return process.exit(res.code);
}

// `fishc openapi import`: the server stubs of the OpenAPI document at `file`, YAML unless its name
// ends in `.json`, printed or written to `out`.
function openapiImport(file: string, out: string | undefined): never {
  let raw = "";
  try {
    raw = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc openapi import: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let doc: Json = null;
  try {
    doc = /\.json$/i.test(file) ? JSON.parse(raw) : parseYaml(raw);
  } catch (e) {
    console.error(
      `fishc openapi import: '${file}' isn't ${/\.json$/i.test(file) ? "JSON" : "YAML"} Fish reads: ${e.message}`,
    );
    process.exit(1);
  }
  const made = stubsSource(doc, basename(file));
  if ("problem" in made) {
    console.error(`fishc openapi import: '${file}' ${made.problem}`);
    return process.exit(1);
  }
  if (out === undefined) process.stdout.write(made.source);
  else {
    try {
      writeFileSync(out!, made.source);
    } catch (e) {
      fail(
        `fishc openapi import: can't write '${out!}': ${(e as { message: string }).message}`,
      );
    }
  }
  return process.exit(0);
}

// `fishc load`: the scenario at `file` run by a driver built as a script, its summary printed
// and optionally written as JSON to `jsonOut`.
function loadFile(file: string, jsonOut?: string): never {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc load: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  try {
    const scenario = scenarioOf(src);
    const problem = unrunnable(scenario);
    if (problem !== undefined)
      fail(`fishc load: '${file}' isn't a scenario: ${problem!}`);
    const args: string[] = jsonOut === undefined ? [] : [jsonOut!];
    return process.exit(runScript(writeLoadProgram(file, scenario), args));
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc load: ${(e as { message: string }).message}`);
    return process.exit(1);
  }
}

// `fishc routes`: prints the routes `file`'s program adds to std's routers, of each router mounted
// in no other, in the order it tries them: the method, the path and where the route is added, with
// the router's name when there are several. A route that never runs, or one meeting another with
// neither the more specific, fails the check as it fails a build.
/** @throws {Error | IoError} */
function routesFile(file: string): never {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc routes: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  try {
    let looked: string[] = [];
    // A check read back from the cache would hold no routes.
    const kept = new Queries(
      file,
      undefined,
      new Map<string, string>(),
    ).checked(sessionWith(false, false, true), looked, undefined);
    const rows = kept.checked.tables.routeTable;
    if (rows.length === 0) {
      console.error(
        `fishc routes: ${file} adds no route with a string method and path to a router it declares`,
      );
      return process.exit(0);
    }
    const several = rows.some((r) => r.router !== rows[0]!.router);
    let methods: usize = 0;
    let paths: usize = 0;
    for (const r of rows) {
      if (r.method.length > methods) methods = r.method.length;
      if (r.path.length > paths) paths = r.path.length;
    }
    for (const r of rows) {
      const at = sourceOf(src, file, r.start, kept.loaded.sources);
      const place = locate(at.src, at.offset);
      console.log(
        `${several ? `${r.router} ` : ""}${r.method.padEnd(methods)}  ${r.path.padEnd(paths)}  ${at.file}:${place.line}:${place.col}`,
      );
    }
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc mock`: serves the OpenAPI document of `file`'s routes, or `file` itself when it is a
// document, from the mock server on `port`, its answers made from `seed`.
/** @throws {Error | IoError} */
function mockFile(file: string, port: string, seed: string): never {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc mock: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let document = resolve(file);
  if (file.endsWith(".fsh")) {
    try {
      let looked: string[] = [];
      // A check read back from the cache would hold no routes.
      const kept = new Queries(
        file,
        undefined,
        new Map<string, string>(),
      ).checked(sessionWith(false, false, true), looked, undefined);
      const info = infoOf(file);
      const made = openapiOf(kept.checked.tables, info.title, info.version);
      const left = made.left.length;
      if (left > 0)
        console.error(
          `fishc mock: ${left} route${left === 1 ? " is" : "s are"} left out; 'fishc openapi ${file}' says why`,
        );
      document = mockDocument(made.document);
    } catch (e) {
      if (e instanceof CompileError) console.error(painted(e, file, src));
      else console.error((e as { message: string }).message);
      process.exit(1);
    }
  } else {
    const why = unservable(src);
    if (why !== undefined) {
      console.error(`fishc mock: '${file}' isn't an OpenAPI document: ${why}`);
      process.exit(1);
    }
  }
  return process.exit(runScript(mockServer(), [document, port, seed]));
}

// The time each of a build's `stages` took, printed when the build was timed, with the files it
// went to, and written as JSON where `--timings-json` asks.
function reportTimings(
  session: Ref<Session>,
  stages: Ref<string[]>,
  start: f64,
) {
  if (session.timings === undefined) return;
  const total = performance.now() - start;
  if (session.timings.report)
    process.stderr.write(
      formatTimings(session.timings, stages, total) +
        (session.timings.functions !== undefined
          ? formatFunctions(session.timings, 20)
          : formatFiles(session.timings, 10)),
    );
  if (session.timings.json !== undefined) {
    try {
      writeFileSync(
        session.timings.json!,
        timingsJson(session.timings, stages, total),
      );
    } catch (e) {
      console.error(
        `fishc: can't write the timings to '${session.timings.json!}': ${e.message}`,
      );
    }
  }
  if (session.timings.memory !== undefined)
    process.stderr.write(formatMemory(session.timings.memory!, stages));
  if (session.timings.usage !== undefined)
    process.stderr.write(formatUsage(session.timings.usage!, stages));
  if (session.timings.tables !== undefined)
    process.stderr.write(session.timings.tables!);
}

// `--timings-json`'s object: the stages in order, FISH_USAGE's readings when kept, and every file.
function timingsJson(
  timings: Ref<Timings>,
  stages: Ref<string[]>,
  total: f64,
): string {
  let staged: { stage: string; ms: f64; note?: string }[] = [];
  let usage: { stage: string; cpu: f64; peak: i64; children: i64 }[] = [];
  for (const s of stages) {
    staged.push({
      stage: s.clone(),
      ms: timings.ms.get(s) ?? 0,
      note: timings.notes.get(s),
    });
    const p =
      timings.usage !== undefined ? timings.usage!.peaks.get(s) : undefined;
    if (p !== undefined)
      usage.push({
        stage: s.clone(),
        cpu: timings.usage!.cpu.get(s) ?? 0,
        peak: p!.own,
        children: p!.children,
      });
  }
  const functions =
    timings.functions !== undefined ? functionCosts(timings) : undefined;
  if (timings.usage === undefined) {
    if (functions === undefined)
      return (
        JSON.stringify({
          version: 1,
          total,
          stages: staged,
          files: fileCosts(timings),
        }) + "\n"
      );
    return (
      JSON.stringify({
        version: 1,
        total,
        stages: staged,
        files: fileCosts(timings),
        functions,
      }) + "\n"
    );
  }
  if (functions === undefined)
    return (
      JSON.stringify({
        version: 1,
        total,
        stages: staged,
        usage,
        files: fileCosts(timings),
      }) + "\n"
    );
  return (
    JSON.stringify({
      version: 1,
      total,
      stages: staged,
      usage,
      files: fileCosts(timings),
      functions,
    }) + "\n"
  );
}

// Validates and expands `--timings=functions` into `--timings` and `--timings-functions`.
export function expandTimingsArg(arg: string): {
  args: string[];
  error?: string;
} {
  if (arg === "--timings=functions")
    return { args: ["--timings", "--timings-functions"] };
  if (arg.startsWith("--timings="))
    return {
      args: [],
      error: `fishc: '${arg}' isn't a timings view; give '--timings' or '--timings=functions'`,
    };
  return { args: [arg] };
}

// Applies `expandTimingsArg` only to compiler options before `--`, leaving child program arguments untouched.
export function expandTimingsArgs(args: Ref<string[]>): {
  args: string[];
  error?: string;
} {
  let out: string[] = [];
  let afterDash = false;
  for (const a of args) {
    if (a === "--") {
      afterDash = true;
      out.push(a.clone());
      continue;
    }
    if (afterDash) {
      out.push(a.clone());
      continue;
    }
    const expanded = expandTimingsArg(a);
    if (expanded.error !== undefined)
      return { args: [], error: expanded.error };
    for (const x of expanded.args) out.push(x);
  }
  return { args: out };
}

// A report's `--top`, 20 rows unless given.
function rowsOf(command: string, top: string | undefined): i64 {
  const rows = top === undefined ? 20 : parseInt(top);
  if (
    rows === undefined ||
    rows < 1 ||
    (top !== undefined && `${rows}` !== top)
  )
    fail(`fishc ${command}: '--top' takes a count of rows, as in --top 30`);
  return rows!;
}

// A .fsh file's compiled output as `build --emit-llvm` gives it, for reports that inspect it.
// A compile error ends the process.
/** @throws {Error | IoError} */
function reportedCompile(
  file: string,
  release: boolean,
  keep: boolean = false,
): { src: string; compiled: Compiled } {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    let looked: string[] = [];
    const compiled = compiledIn(
      newCompilation(plain(sessionWith(false, false))),
      src,
      file,
      release,
      "unwind",
      false,
      false,
      false,
      looked,
      false,
      keep,
    );
    return { src, compiled };
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    return process.exit(1);
  }
}

// A .fsh file's IR as `build --emit-llvm` gives it, for the reports that read it. A compile error
// ends the process.
/** @throws {Error | IoError} */
function reportedIr(file: string, release: boolean): string {
  return reportedCompile(file, release).compiled.ir.join("\n");
}

// `fishc bloat`: a .fsh file's IR by function and generic body, or a binary's machine code.
/** @throws {Error | IoError} */
function bloatReport(
  file: string,
  release: boolean,
  top: string | undefined,
  json: boolean,
  why: boolean,
): never {
  const rows = rowsOf("bloat", top);
  if (!existsSync(file)) fail(`fishc bloat: '${file}' doesn't exist`);
  if (why) {
    if (!file.endsWith(".fsh"))
      fail(
        "fishc bloat: '--why' needs a .fsh source file to trace call sites and type arguments, not a binary",
      );
    const { src, compiled } = reportedCompile(file, release, true);
    const sized = irFunctions(compiled.ir.join("\n"));
    const report = bloatWhyOf(
      compiled.checked,
      sized,
      src,
      file,
      compiled.loaded.sources,
    );
    process.stdout.write(
      json ? bloatWhyJson(report) : formatBloatWhy(report, rows),
    );
    return process.exit(0);
  }
  let sized: Sized[];
  let unit = "IR text";
  if (file.endsWith(".fsh")) {
    sized = irFunctions(reportedIr(file, release));
  } else {
    if (release)
      fail(
        "fishc bloat: '--release' chooses how a .fsh file is compiled, and a binary is measured as it was built; leave it out",
      );
    if (which("nm") === null)
      fail(
        "fishc bloat: reading a binary's symbols needs nm, which isn't on PATH; install the Xcode command line tools or binutils",
      );
    const done = spawnSync("nm", ["-n", file]);
    if (done.status !== 0)
      fail(
        `fishc bloat: nm can't read '${file}': ${new TextDecoder().decode(done.stderr).trim()}`,
      );
    sized = binaryFunctions(new TextDecoder().decode(done.stdout));
    unit = "machine code";
  }
  const report = bloat(unit, sized);
  process.stdout.write(json ? bloatJson(report) : formatBloat(report, rows));
  return process.exit(0);
}

// `fishc bloat --diff` and `fishc allocs --diff`: two saved `--json` reports compared.
/** @throws {Error | IoError} */
function reportDiff(
  command: string,
  before: string,
  after: string,
  top: string | undefined,
): never {
  const rows = rowsOf(command, top);
  for (const path of [before, after])
    if (!existsSync(path))
      fail(
        `fishc ${command}: '${path}' doesn't exist; save a report with fishc ${command} <file> --json > <report.json>`,
      );
  let reading = before;
  let text = "";
  try {
    if (command === "bloat") {
      const a = readBloat(readFileSync(before, "utf8"));
      reading = after;
      const b = readBloat(readFileSync(after, "utf8"));
      reading = "";
      text = bloatDiff(a, b, rows);
    } else {
      const a = readAllocs(readFileSync(before, "utf8"));
      reading = after;
      const b = readAllocs(readFileSync(after, "utf8"));
      reading = "";
      text = allocsDiff(a, b, rows);
    }
  } catch (e) {
    fail(
      `fishc ${command} --diff: ${reading === "" ? "" : `'${reading}' `}${e.message}`,
    );
  }
  process.stdout.write(text);
  return process.exit(0);
}

// `fishc demangle`: standard input to standard output with each of the compiler's symbols in it
// named as Fish names it, from the table beside `binary`, or `names`, when one is given.
/** @throws {Error | IoError} */
function demangleReport(
  binary: string | undefined,
  names: string | undefined,
): never {
  if (binary !== undefined && names !== undefined)
    fail("fishc demangle: give a binary or '--names <file>', not both");
  if (binary !== undefined && !existsSync(binary))
    fail(`fishc demangle: '${binary}' doesn't exist`);
  const path =
    names !== undefined
      ? names!
      : binary !== undefined
        ? `${binary!}.fshnames`
        : undefined;
  let table = new Map<string, string>();
  if (path !== undefined) {
    if (!existsSync(path!))
      fail(
        binary !== undefined
          ? `fishc demangle: '${binary!}' has no names table beside it, '${path!}'; build it again with this fishc`
          : `fishc demangle: '${path!}' doesn't exist`,
      );
    try {
      table = namesFrom(readFileSync(path!, "utf8"));
    } catch (e) {
      fail(
        `fishc demangle: '${path!}' isn't a names table: ${(e as { message: string }).message}`,
      );
    }
  }
  process.stdout.write(
    demangled(new TextDecoder().decode(readFileSync(0)), table),
  );
  return process.exit(0);
}

// `fishc crash`: resolve a crash report's backtrace addresses to Fish function names and source
// lines using its build ID, split debug info (.dSYM / .debug) and `.fshnames` table.
/** @throws {Error | IoError} */
function crashReport(
  reportPath: string,
  binary: string | undefined,
  symbols: string | undefined,
  json: boolean,
): never {
  try {
    const resolved = symbolicateCrash(reportPath, binary, symbols);
    process.stdout.write(
      json ? formatCrashJson(resolved) : formatCrashText(resolved),
    );
  } catch (e) {
    fail(`fishc crash: ${(e as { message: string }).message}`);
  }
  return process.exit(0);
}

// `fishc allocs`: the heap allocation sites in a .fsh file's IR, through the runtime functions
// that may allocate, by function and generic body.
/** @throws {Error | IoError} */
function allocsReport(
  file: string,
  release: boolean,
  top: string | undefined,
  json: boolean,
): never {
  const rows = rowsOf("allocs", top);
  if (!file.endsWith(".fsh"))
    fail(
      `fishc allocs: '${file}' isn't a .fsh file; allocation sites are read from the IR a program compiles to`,
    );
  if (!existsSync(file)) fail(`fishc allocs: '${file}' doesn't exist`);
  const report = allocs(
    reportedIr(file, release),
    allocators(
      [NATIVE, TLS_NATIVE, ZLIB_NATIVE, SQLITE_NATIVE, JS_NATIVE].join("\n"),
    ),
  );
  process.stdout.write(json ? allocsJson(report) : formatAllocs(report, rows));
  return process.exit(0);
}

// `fishc layout`: a type's layout, as `layoutsOf` gives it.
/** @throws {Error | IoError} */
function layoutTypes(
  file: string,
  named: string,
  json: boolean,
  layoutSeed?: u64,
): never {
  if (!file.endsWith(".fsh"))
    fail(
      `fishc layout: '${file}' isn't a .fsh file; a type is laid out as the program that names it compiles it`,
    );
  if (!existsSync(file)) fail(`fishc layout: '${file}' doesn't exist`);
  if (named.trim() === "")
    fail(
      "fishc layout: name a type, as in fishc layout main.fsh Shape or 'Box<i64>'",
    );
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    const layouts = layoutsOf(file, src, named, layoutSeed);
    process.stdout.write(json ? layoutsJson(layouts) : formatLayouts(layouts));
  } catch (e) {
    // An error in the type named is shown under the line the probe gives it.
    if (e instanceof CompileError)
      console.error(painted(e, file, probing(src, named)));
    else console.error(`fishc layout: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc codemod`: the transform in `transform` run over the files `paths` name.
function codemodReport(
  transform: string,
  paths: string[],
  dryRun: boolean,
): never {
  if (!transform.endsWith(".fsh"))
    fail(`fishc codemod: '${transform}' isn't a .fsh file`);
  if (!existsSync(transform))
    fail(`fishc codemod: '${transform}' doesn't exist`);
  let src = "";
  try {
    src = readFileSync(transform, "utf8");
    process.exit(codemodPaths(cachedSession(), transform, paths, dryRun));
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, transform, src));
    else console.error(`fishc codemod: ${(e as { message: string }).message}`);
    process.exit(1);
  }
}

// `fishc expand`: `file` printed with its macros, decorators and derives expanded.
function expandReport(file: string): never {
  if (!file.endsWith(".fsh")) fail(`fishc expand: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc expand: '${file}' doesn't exist`);
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    process.stdout.write(expandFile(cachedSession(), file, src));
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc expand: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc db check`: the program at `file` checked, then each of its sql templates planned by the
// Postgres at `url`, its warnings and errors printed; 1 when Postgres couldn't plan one, or with
// `strict` when any warned.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
async function dbCheck(
  file: string,
  url: string | undefined,
  strict: boolean,
): Promise<i64> {
  if (url === undefined || url === "")
    fail(
      "fishc db check: give the database to plan against with --url <postgres url>, or set DATABASE_URL",
    );
  if (!file.endsWith(".fsh"))
    fail(`fishc db check: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc db check: '${file}' doesn't exist`);
  let src = "";
  let queries: PlannedQuery[];
  let sources: Source[] = [];
  try {
    src = readFileSync(file, "utf8");
    analyze(cachedSession(), src, file);
    const found = queriesOf(newSession(), file, src);
    queries = found.queries;
    sources = found.sources;
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc db check: ${(e as { message: string }).message}`);
    return 1;
  }
  let found: CompileError[];
  try {
    found = await planAll(url!, queries);
  } catch (e) {
    console.error(`fishc db check: ${(e as { message: string }).message}`);
    return 1;
  }
  let errors = 0;
  for (let i: usize = 0; i < found.length; i++) {
    found[i]!.sources = sources.clone();
    const f: Ref<CompileError> = found[i]!;
    const warning = f.code.startsWith("W");
    if (!warning) errors++;
    console.error(painted(f, file, src, warning ? "warning" : "error") + "\n");
  }
  const warned = (found.length as i64) - errors;
  console.error(
    `fishc db check: planned ${queries.length} ${queries.length === 1 ? "query" : "queries"}: ${warned} ${warned === 1 ? "warning" : "warnings"}, ${errors} ${errors === 1 ? "error" : "errors"}`,
  );
  return errors > 0 || (strict && warned > 0) ? 1 : 0;
}

// `fishc sandbox`: the profile allowing what the program at `args[0]` uses, from its source or with
// `learn` from a run of the built program with the rest of `args`, written to `out` or printed.
function sandboxReport(
  args: string[],
  learn: boolean,
  osName: string | undefined,
  out: string | undefined,
): never {
  if (osName !== undefined && osName !== "macos" && osName !== "linux")
    fail(`fishc sandbox: --os takes macos or linux, not '${osName!}'`);
  const os: SandboxOs =
    osName === "macos" ? "macos" : osName === "linux" ? "linux" : hostOs();
  const file = args[0]!;
  let allowed: Allowed = {
    capabilities: new Map(),
    reads: [],
    writes: [],
    learned: false,
    program: "",
  };
  let status: i64 = 0;
  let src = "";
  try {
    if (learn) {
      const ran = learnRun(args, os);
      allowed = ran.allowed;
      status = ran.status;
    } else {
      if (!file.endsWith(".fsh"))
        fail(
          `fishc sandbox: '${file}' isn't a .fsh file; to learn from a built program, give --learn -- <program>`,
        );
      if (!existsSync(file)) fail(`fishc sandbox: '${file}' doesn't exist`);
      src = readFileSync(file, "utf8");
      allowed = derivedOf(cachedSession(), file, src);
    }
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc sandbox: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  const profile = profileFor(allowed, os);
  if (out === undefined) process.stdout.write(profile);
  else {
    try {
      writeFileSync(out!, profile);
    } catch (e) {
      fail(`fishc sandbox: can't write '${out!}': ${e.message}`);
    }
  }
  console.error(
    `fishc sandbox: ${learn ? `the run exited ${status}; ` : ""}allowed ${describe(allowed)}`,
  );
  return process.exit(0);
}

// `fishc type`: the type and declaration at `where`, a `<file.fsh>:<line>:<col>` position.
function typeReport(where: string): never {
  const m = /^(.+\.fsh):(\d+):(\d+)$/.exec(where);
  if (m === null) fail(usageOf("type"));
  const file = m![1]!;
  const line = parseInt(m![2]!)! as usize;
  const col = parseInt(m![3]!)! as usize;
  if (line === 0 || col === 0)
    fail(`fishc type: lines and columns count from 1`);
  if (!existsSync(file)) fail(`fishc type: '${file}' doesn't exist`);
  let src = "";
  let out = "";
  try {
    src = readFileSync(file, "utf8");
    out = typeAt(cachedSession(), resolve(file), src, line, col, process.cwd());
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc type: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  if (out === "") {
    console.error(`fishc type: nothing at ${where} has a type`);
    process.exit(1);
  }
  process.stdout.write(out);
  return process.exit(0);
}

// `fishc trace-to-test`: the OTLP trace in `file` as a test file replaying each request it
// recorded, printed or written to `out`. `app` names the module and the function in it giving the
// Router, as `src/main.fsh:app`; the import is written relative to `out`.
function traceToTest(
  file: string,
  app: string,
  out: string | undefined,
): never {
  const colon = app.lastIndexOf(":");
  const module = colon > 0 ? app.slice(0, colon) : app;
  const factory = colon > 0 ? app.slice(colon + 1) : "app";
  if (!module.endsWith(".fsh") || !/^[A-Za-z_$][\w$]*$/.test(factory))
    fail(
      `fishc trace-to-test: --app takes a module and the function giving its Router, as in 'src/main.fsh:app', not '${app}'`,
    );
  let json = "";
  try {
    json = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc trace-to-test: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let found: { replays: Replay[]; skipped: usize } = {
    replays: [],
    skipped: 0,
  };
  try {
    found = replaysOf(json);
  } catch (e) {
    fail(
      `fishc trace-to-test: '${file}' doesn't read as a trace: ${(e as { message: string }).message}`,
    );
  }
  if (found.replays.length === 0)
    fail(
      `fishc trace-to-test: '${file}' records no request: it holds no server span with a path, which serve's spans record as 'url.path'`,
    );
  if (found.skipped > 0)
    console.error(
      `fishc trace-to-test: ${found.skipped} server span${found.skipped === 1 ? " records" : "s record"} no path and ${found.skipped === 1 ? "is" : "are"} left out`,
    );
  let imported = relative(out === undefined ? "." : dirname(out!), module)
    .split(sep)
    .join("/");
  if (!imported.startsWith(".")) imported = `./${imported}`;
  const text = testFile(found.replays, imported, factory);
  if (out === undefined) process.stdout.write(text);
  else {
    try {
      writeFileSync(out!, text);
    } catch (e) {
      fail(`fishc trace-to-test: can't write '${out!}': ${e.message}`);
    }
  }
  return process.exit(0);
}

// `fishc schema proto`: a proto3 file from a Fish gRPC service's types, keeping field numbers
// stable when an existing `.proto` file is already at `out` or given via `--previous`.
function schemaProto(
  file: string,
  out: string | undefined,
  packageName: string | undefined,
  previousPath: string | undefined,
): never {
  if (!file.endsWith(".fsh"))
    fail(`fishc schema proto: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc schema proto: '${file}' doesn't exist`);
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc schema proto: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let previous: string | undefined = undefined;
  if (previousPath !== undefined) {
    if (!existsSync(previousPath))
      fail(`fishc schema proto: '${previousPath}' doesn't exist`);
    try {
      previous = readFileSync(previousPath, "utf8");
    } catch (e) {
      fail(
        `fishc schema proto: can't read '${previousPath}': ${(e as { message: string }).message}`,
      );
    }
  } else if (out !== undefined && existsSync(out!)) {
    try {
      previous = readFileSync(out!, "utf8");
    } catch (e) {
      fail(
        `fishc schema proto: can't read existing '${out!}': ${(e as { message: string }).message}`,
      );
    }
  }
  const made = protoSchemaFromFile(
    file,
    src,
    (p: string): string | undefined => {
      if (!existsSync(p)) return undefined;
      try {
        return readFileSync(p, "utf8");
      } catch {
        return undefined;
      }
    },
    { packageName, previous },
  );
  if ("problem" in made) {
    console.error(`fishc schema proto: '${file}' ${made.problem}`);
    return process.exit(1);
  }
  if (out === undefined) process.stdout.write(made.proto);
  else {
    try {
      writeFileSync(out!, made.proto);
    } catch (e) {
      fail(
        `fishc schema proto: can't write '${out!}': ${(e as { message: string }).message}`,
      );
    }
  }
  return process.exit(0);
}

// `fishc schema import`: Fish types for the JSON Schema at `file`, printed or written to `out`.
function schemaImport(
  file: string,
  out: string | undefined,
  name: string | undefined,
): never {
  let raw = "";
  try {
    raw = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc schema import: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  let doc: Json = null;
  try {
    doc = JSON.parse(raw);
  } catch (e) {
    console.error(
      `fishc schema import: '${file}' isn't JSON: ${(e as { message: string }).message}`,
    );
    process.exit(1);
  }
  const made = schemaImportSource(doc, basename(file), name);
  if ("problem" in made) {
    console.error(`fishc schema import: '${file}' ${made.problem}`);
    return process.exit(1);
  }
  if (out === undefined) process.stdout.write(made.source);
  else {
    try {
      writeFileSync(out!, made.source);
    } catch (e) {
      fail(
        `fishc schema import: can't write '${out!}': ${(e as { message: string }).message}`,
      );
    }
  }
  return process.exit(0);
}

// `fishc schema`: the JSON Schema of the type `named` stands for in `file`, resolved as an
// annotation at the file's end would resolve it, printed or written to `out`.
function schemaFile(
  file: string,
  named: string,
  pretty: boolean,
  out: string | undefined,
): never {
  if (!file.endsWith(".fsh")) fail(`fishc schema: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc schema: '${file}' doesn't exist`);
  if (named.trim() === "")
    fail(
      "fishc schema: name a type, as in fishc schema main.fsh User or 'Page<User>'",
    );
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    const checked = laidOutCheck(file, probing(src, named));
    const t = probedType(checked);
    if (t === undefined)
      fail(
        `fishc schema: '${named}' is an interface, which says what values do rather than what JSON holds; name a type or class`,
      );
    const document = jsonSchemaOf(checked.tables.typing, t!, named);
    const text = pretty ? indented(document) : document;
    if (out === undefined) console.log(text);
    else writeFileSync(out!, `${text}\n`);
  } catch (e) {
    // A generic type has a schema only for each choice of its type arguments.
    if (
      e instanceof CompileError &&
      e.code === "E0106" &&
      e.message.endsWith("but got 0") &&
      /^[A-Za-z_$][\w$]*$/.test(named)
    )
      fail(
        `fishc schema: '${named}' is generic, so it has no schema until its type arguments are given; name it with them, as in '${named}<string>'`,
      );
    if (e instanceof CompileError)
      console.error(painted(e, file, probing(src, named)));
    else console.error(`fishc schema: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc eval`: `file`'s default export, computed while compiling, printed or written to `out`.
function evalFile(
  file: string,
  format: string,
  out: string | undefined,
  session: BuildSession,
): never {
  if (format !== "json" && format !== "yaml" && format !== "toml")
    fail(`fishc eval: --format takes json, yaml or toml, not '${format}'`);
  if (!file.endsWith(".fsh")) fail(`fishc eval: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc eval: '${file}' doesn't exist`);
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    const text = evaluate(
      session,
      resolve(file),
      src,
      format === "yaml" ? "yaml" : format === "toml" ? "toml" : "json",
    );
    if (out === undefined) process.stdout.write(text);
    else writeFileSync(out!, text);
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc eval: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc deploy`: generate Kubernetes YAML or Terraform HCL derived from a program's ports,
// config types, migrations and routes.
function deployFile(
  file: string | undefined,
  emit: string | undefined,
  out: string | undefined,
  name: string | undefined,
  image: string | undefined,
  namespace: string | undefined,
  replicasRaw: string | undefined,
): never {
  const targetRes = parseDeployTarget(emit);
  if (targetRes.error !== undefined) fail(`fishc deploy: ${targetRes.error!}`);

  let replicas: i64 | undefined = undefined;
  if (replicasRaw !== undefined) {
    const parsed = wholeNumber(replicasRaw!);
    if (parsed === undefined)
      fail(
        `fishc deploy: --replicas takes a whole number above 0, not '${replicasRaw!}'`,
      );
    replicas = parsed! as i64;
  }

  let entryPath = file;
  if (entryPath === undefined) {
    const manifestPath = findManifest(process.cwd());
    if (manifestPath !== undefined) {
      try {
        const m = loadManifest(manifestPath!);
        const candidate = join(m.dir, m.entry);
        if (existsSync(candidate)) entryPath = candidate;
      } catch (e) {
        fail(`fishc deploy: ${(e as { message: string }).message}`);
      }
    }
    if (entryPath === undefined && existsSync("src/main.fsh"))
      entryPath = "src/main.fsh";
    if (entryPath === undefined && existsSync("main.fsh"))
      entryPath = "main.fsh";
    if (entryPath === undefined)
      fail(
        "fishc deploy: no entry file given and no fish.toml or src/main.fsh found",
      );
  }
  if (!entryPath!.endsWith(".fsh"))
    fail(`fishc deploy: '${entryPath!}' isn't a .fsh file`);
  if (!existsSync(entryPath!))
    fail(`fishc deploy: '${entryPath!}' doesn't exist`);

  let src = "";
  try {
    src = readFileSync(entryPath!, "utf8");
    let looked: string[] = [];
    const kept = new Queries(
      entryPath!,
      undefined,
      new Map<string, string>(),
    ).checked(sessionWith(false, false, true), looked, undefined);

    let opts: DeployOptions = {};
    if (name !== undefined) opts.name = name!;
    if (image !== undefined) opts.image = image!;
    if (namespace !== undefined) opts.namespace = namespace!;
    if (replicas !== undefined) opts.replicas = replicas!;

    const extracted = extractDeployPlan(
      kept.loaded,
      kept.checked.tables.routeTable,
      process.cwd(),
      opts,
    );
    if (extracted.error !== undefined)
      fail(`fishc deploy: ${extracted.error!}`);

    const files = emitDeployTarget(extracted.plan!, targetRes.target!);
    if (out === undefined) {
      process.stdout.write(formatDeployStdout(files, targetRes.target!));
    } else {
      const written = writeDeployFiles(out!, files);
      for (const p of written) console.log(p);
    }
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, entryPath!, src));
    else console.error(`fishc deploy: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc env`: settings reference from `loadEnv<T>()` types and `process.env` reads, as text, JSON
// or `.env.example`, or checking that an existing file is up to date.
function envFile(
  file: string,
  format: string | undefined,
  json: boolean,
  out: string | undefined,
  check: boolean,
  checkPath: string | undefined,
  session: BuildSession,
): never {
  if (!file.endsWith(".fsh")) fail(`fishc env: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc env: '${file}' doesn't exist`);
  const target = check ? (checkPath ?? out ?? ".env.example") : out;
  const resolved = resolveEnvFormat(format, json, target, check);
  if (resolved.error !== undefined) fail(`fishc env: ${resolved.error!}`);
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    let compilation = newCompilation(session);
    const loaded = load(compilation, resolve(file), src);
    const report = envReport(loaded, process.cwd());
    const text = formatEnvReport(report, resolved.format!);
    if (check) {
      const res = checkEnvFile(target!, text);
      if (!res.ok) {
        if (res.missing) {
          console.error(
            `fishc env: '${res.path}' does not exist; run 'fishc env ${file} --format ${resolved.format!} --out ${res.path}' to create it`,
          );
        } else {
          console.error(`fishc env: '${res.path}' is out of date`);
          const diff = unifiedDiff(res.path, res.actual, res.expected);
          if (diff !== "") console.error(diff);
        }
        process.exit(1);
      }
      process.exit(0);
    }
    if (out === undefined) process.stdout.write(text);
    else writeFileSync(out!, text);
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc env: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc unused`: the files, exports and dependencies of the package around `dir` that none of its
// entry points reach, as text or JSON.
/** @throws {IoError} */
function unusedIn(dir: string, json: boolean): i64 {
  if (!existsSync(dir) || !statSync(dir).isDirectory())
    fail(
      `fishc unused: '${dir}' isn't a directory; give a package's directory, or run it inside one`,
    );
  const found = findManifest(dir);
  let root = dir;
  let entries: string[] = [];
  let dependencies: string[] = [];
  if (found !== undefined) {
    try {
      const m = loadManifest(found);
      root = m.dir;
      entries = [join(m.dir, m.entry), join(m.dir, m.lib)];
      for (const d of m.dependencies) dependencies.push(d.name);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      console.error(
        painted(
          e,
          relative(process.cwd(), found!),
          readFileSync(found!, "utf8"),
        ),
      );
      return 1;
    }
  }
  const u = unused(root, entries, dependencies);
  console.log(json ? indented(JSON.stringify(u)) : formatUnused(u));
  return 0;
}

// A saved `fishc survey --json` report read back, or the CLI fails naming it as `role`.
function savedSurvey(path: string, role: string): SurveyReport {
  try {
    if (!existsSync(path)) throw new Error("it doesn't exist");
    if (!statSync(path).isFile()) throw new Error("it isn't a file");
    // A saved report is kilobytes; anything far larger isn't one.
    if (statSync(path).size > 64 * 1024 * 1024)
      throw new Error("it is too large to be a saved survey");
    return readReport(readFileSync(path, "utf8"));
  } catch (e) {
    return fail(
      `fishc survey: the ${role} '${path}' can't be compared: ${(e as { message: string }).message}`,
    );
  }
}

// A directory `fishc <command>` can read, holding TypeScript.
/** @throws {IoError} */
function checkProject(
  dir: string,
  fish: boolean = false,
  exclude: string[] = [],
  command: string = "survey",
) {
  if (!existsSync(dir)) fail(`fishc ${command}: '${dir}' doesn't exist`);
  if (!statSync(dir).isDirectory())
    fail(
      `fishc ${command}: '${dir}' is a file; give the directory of a TypeScript project`,
    );
  try {
    readdirSync(dir);
  } catch (e) {
    fail(
      `fishc ${command}: '${dir}' can't be read: ${(e as { message: string }).message}`,
    );
  }
  const excluding = exclude.length > 0;
  if (sources(dir, fish, exclude).length === 0)
    fail(
      `fishc ${command}: '${dir}' holds no TypeScript ${fish ? "or Fish " : ""}files (.ts, .tsx or .mts${fish ? ", or .fsh" : ""}, outside node_modules${excluding ? " and what --exclude leaves out" : ""})`,
    );
}

// The first exercise in `dir`, from `from` on, that doesn't compile, and its error as fishc check
// prints it; undefined when they all do.
/** @throws {IoError} */
function unsolved(
  dir: string,
  from: usize,
): { at: usize; error: string } | undefined {
  for (let i = from; i < EXERCISES.length; i++) {
    const path = join(dir, EXERCISES[i]!.file);
    const shown = join(FOLDER, EXERCISES[i]!.file);
    try {
      checkedFile(sessionWith(false, false, true), path);
    } catch (e) {
      if (e instanceof CompileError)
        return { at: i, error: painted(e, shown, readFileSync(path, "utf8")) };
      return { at: i, error: (e as { message: string }).message };
    }
  }
  return undefined;
}

// `fishc learn`: writes the exercises missing from `fish-learn/`, then shows the first that doesn't
// compile and waits for it to be saved, going on to the next once it compiles, until all do. With
// `hint`, the hint of the first that doesn't; with `once`, the first that doesn't, without waiting.
// Gives the exit code: 0 once every exercise compiles.
// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {IoError} */
async function learn(hint: boolean, once: boolean): Promise<i64> {
  const dir = join(process.cwd(), FOLDER);
  mkdirSync(dir, { recursive: true });
  for (let i: usize = 0; i < EXERCISES.length; i++) {
    const path = join(dir, EXERCISES[i]!.file);
    if (!existsSync(path)) writeFileSync(path, exerciseText(i, EXERCISES[i]!));
  }
  const done = `every one of the ${EXERCISES.length} exercises compiles; you've finished the tutorial`;
  let found = unsolved(dir, 0);
  if (hint) {
    console.log(
      found === undefined
        ? done
        : `${join(FOLDER, EXERCISES[found!.at]!.file)}: ${EXERCISES[found!.at]!.hint}`,
    );
    return 0;
  }
  while (found !== undefined) {
    const at = found!.at;
    const path = join(dir, EXERCISES[at]!.file);
    console.log(
      `exercise ${at + 1} of ${EXERCISES.length}: ${join(FOLDER, EXERCISES[at]!.file)}\n`,
    );
    console.error(found!.error);
    if (once) return 1;
    console.log("fix it and save the file; 'fishc learn hint' gives a hint\n");
    const seen = statSync(path).mtimeMs;
    while (statSync(path).mtimeMs === seen) await sleep(300);
    found = unsolved(dir, at);
    if (found === undefined || found!.at !== at)
      console.log(`exercise ${at + 1} compiles\n`);
  }
  console.log(done);
  return 0;
}

// `fishc client --types`: the `.d.ts` declarations of a file's exported types, printed or written
// to `out`.
/** @throws {IoError} */
function typesFile(file: string, out: string | undefined): never {
  let src = "";
  try {
    src = readFileSync(file, "utf8");
  } catch (e) {
    fail(
      `fishc client: can't read '${file}': ${(e as { message: string }).message}`,
    );
  }
  try {
    const parsed = parseWithComments(src, { last: 0 });
    const text = typesOf(src, parsed.program, basename(file));
    if (out === undefined) process.stdout.write(text);
    else writeFileSync(out!, text);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    console.error(painted(e, file, src));
    process.exit(1);
  }
  return process.exit(0);
}

// The line a TypeScript member's generated files start with: a hash of the workspace's Fish
// sources (every Fish member's files and manifest, and the lock) and of fishc's version, so a
// change to any of them, or another fishc, writes them again.
/** @throws {IoError} */
function sourceStamp(ws: Ref<Workspace>): string {
  let hash = createHash("sha256");
  hash.update(VERSION);
  let problems: string[] = [];
  for (const m of ws.members) {
    for (const f of [join(m.dir, MANIFEST), ...fishFiles(m.dir, problems)]) {
      hash.update(`\0${relative(ws.dir, f)}\0`);
      hash.update(readFileSync(f, "utf8"));
    }
  }
  const lock = join(ws.dir, "fish.lock");
  if (existsSync(lock)) hash.update(readFileSync(lock, "utf8"));
  return `// fishc source ${hash.digest("hex")}; written from the Fish members, so change them and build again`;
}

// Whether a generated file was written from the sources `stamp` describes.
/** @throws {IoError} */
function fresh(file: string, stamp: string): boolean {
  return (
    existsSync(file) && readFileSync(file, "utf8").startsWith(`${stamp}\n`)
  );
}

// Writes the Fish member's client, from its entry's routes, and the exported types of its lib, or
// its entry when it has none, into each TypeScript member importing it, as `client.ts` and
// `types.d.ts`, when the Fish sources changed since they were written, or always with `force`.
// Says on stderr what it wrote, from the workspace's root. A member that doesn't check writes
// nothing, its error printed with `report`, and gives false.
// ponytail: a stale write checks the member once more beside its build, as routes don't survive
// the check cache; reuse the build's own check if that cost shows up in watch.
/** @throws {Error | IoError} */
function writeImports(
  ws: Ref<Workspace>,
  member: Ref<Member>,
  force: boolean,
  report: boolean,
): boolean {
  const imports = tsImportsOf(ws, member.name);
  if (imports.length === 0) return true;
  const stamp = sourceStamp(ws);
  const stale = imports.filter(
    (i) => force || !fresh(join(i.out, "types.d.ts"), stamp),
  );
  if (stale.length === 0) return true;
  let at = join(member.dir, MANIFEST);
  let client: string | undefined = undefined;
  let types: string;
  try {
    const manifest = loadManifest(at);
    const entry = join(member.dir, manifest.entry);
    const lib = join(member.dir, manifest.lib);
    if (existsSync(entry)) {
      at = entry;
      let looked: string[] = [];
      const kept = new Queries(
        entry,
        undefined,
        new Map<string, string>(),
      ).checked(sessionWith(false, false, true), looked, undefined);
      client = clientOf(
        kept.checked.tables,
        `${member.name}/${manifest.entry}`,
      ).code;
    }
    at = existsSync(lib) ? lib : entry;
    const src = readFileSync(at, "utf8");
    types = typesOf(
      src,
      parseWithComments(src, { last: 0 }).program,
      `${member.name}/${relative(member.dir, at)}`,
    );
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    if (report)
      console.error(
        painted(
          e,
          relative(process.cwd(), at),
          existsSync(at) ? readFileSync(at, "utf8") : "",
        ),
      );
    return false;
  }
  for (const i of stale) {
    mkdirSync(i.out, { recursive: true });
    if (client !== undefined)
      writeFileSync(
        join(i.out, "client.ts"),
        `${stamp}\n${client!.trimEnd()}\n`,
      );
    writeFileSync(join(i.out, "types.d.ts"), `${stamp}\n${types}`);
    console.error(
      `fishc: wrote ${relative(ws.dir, i.out)} for ${i.by} from ${member.name}`,
    );
  }
  return true;
}

// Brings the TypeScript members' imports of the package in `dir` up to date when it is a Fish
// member of a workspace. One that doesn't check leaves them as they are, for its build to report.
function refreshImports(dir: string): void {
  try {
    const ws = workspaceOf(dir);
    if (ws === undefined) return;
    const real = realpathSync(dir);
    const member = ws!.members.find((m) => m.dir === real);
    if (member !== undefined) writeImports(ws!, member!, false, false);
  } catch (e) {
    if (!(e instanceof CompileError))
      console.error(
        `fishc: the TypeScript members' imports weren't written: ${(e as { message: string }).message}`,
      );
  }
}

// `fishc client` with no file: the client and types of every Fish member a TypeScript member of
// the workspace around the working directory imports, written again.
/** @throws {Error | IoError} */
function clientImports(): never {
  let ws: Workspace | undefined = undefined;
  try {
    ws = workspaceAbove(realpathSync(process.cwd()));
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    console.error(
      painted(
        e,
        e.sources.length > 0 ? e.sources[0]!.file : MANIFEST,
        e.sources.length > 0 ? e.sources[0]!.src : "",
      ),
    );
    process.exit(1);
  }
  if (ws === undefined || ws!.typescript.every((t) => t.imports.length === 0))
    fail(
      `fishc client: give a file, or run it in a workspace with a TypeScript member importing Fish members, as in "fish": { "imports": { "api": "src/api" } } in its package.json`,
    );
  for (const m of ws!.members) {
    if (!writeImports(ws!, m, true, true)) process.exit(1);
  }
  return process.exit(0);
}

// `fishc doc`: the package's files, or the one named, as HTML pages and an index in `out`,
// `build/doc` by default. Gives the exit code.
/** @throws {IoError} */
function docSite(file: string | undefined, out: string | undefined): i64 {
  const manifest = findManifest(process.cwd());
  const root = manifest !== undefined ? dirname(manifest!) : process.cwd();
  let problems: string[] = [];
  const files =
    file !== undefined ? [resolve(file!)] : fishFiles(root, problems);
  for (const message of problems)
    console.error(message.replace(/^fishc fmt/, "fishc doc"));
  const dir = out ?? join(root, "build", "doc");
  mkdirSync(dir, { recursive: true });
  let modules: { file: string; items: Documented[] }[] = [];
  for (const f of files) {
    const src = readFileSync(f, "utf8");
    const shown = relative(root, f);
    try {
      const parsed = parseWithComments(src, { last: 0 });
      const items = documented(src, parsed.program, parsed.comments);
      writeFileSync(join(dir, pageName(shown)), modulePage(shown, items));
      modules.push({ file: shown, items });
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      console.error(painted(e, f, src));
      return 1;
    }
  }
  writeFileSync(join(dir, "index.html"), indexPage(basename(root), modules));
  const where = relative(process.cwd(), dir);
  console.log(
    `wrote ${modules.length} module page${modules.length === 1 ? "" : "s"} and an index to ${where === "" ? "." : where}`,
  );
  return 0;
}

// `fishc build --addon`: the file's exports as a Node and Bun addon, `<name>.node` beside it unless
// `out` says where, with the `.d.ts` declaring them beside that. With `cache`, as a Bun plugin
// importing the file runs it: the addon is kept in fishc's cache and built only when something it
// was built from changed, its path is printed on stdout, and the declarations go beside the file as
// `<name>.d.fsh.ts`, where TypeScript looks for those of an import of `<name>.fsh`. Gives the exit code.
/** @throws {IoError} */
function buildAddon(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
  debug: boolean,
  cache: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  const kind = `addons/${release ? "release" : "dev"}`;
  const dir = scratchDir("fishc-addon-");
  const entry = join(dir, "addon.fsh");
  let output = out ?? join(dirname(file), `${stem(file)}.node`);
  let building = "";
  try {
    const from = relative(dir, resolve(file));
    const made = addonOf(src, from.startsWith(".") ? from : `./${from}`);
    if (cache) {
      const declared = join(
        dirname(file),
        `${basename(file, ".fsh")}.d.fsh.ts`,
      );
      // Written only when changed, so a watcher on the project doesn't see every import touch it.
      if (!existsSync(declared) || readFileSync(declared, "utf8") !== made.dts)
        writeFileSync(declared, made.dts);
      const kept = cachedScript(file, kind, "addon.node");
      if (kept !== undefined) {
        console.log(kept);
        return 0;
      }
      building = scriptBuildPath(file, kind, "addon.node");
      output = building;
    }
    writeFileSync(entry, made.fish);
    writeFileSync(join(dir, "glue.fsh"), made.glue);
    const built = buildLibrary(
      session,
      entry,
      resolve(output),
      "shared",
      release,
      "unwind",
      [],
      hostTarget(),
      debug,
      join(dir, "glue.fsh"),
    );
    for (const w of built.warnings)
      console.error(painted(w, file, src, "warning"));
    if (cache) {
      // The generated entry is gone once this returns, so the record leaves it out.
      const real = realpathSync(dir);
      const read = built.looked.filter(
        (p) => !p.startsWith(dir) && !p.startsWith(real),
      );
      console.log(keepScript(file, building, read, kind, "addon.node"));
    } else writeFileSync(`${output.replace(/\.node$/, "")}.d.ts`, made.dts);
    return 0;
  } catch (e) {
    // An error in the generated entry is shown against it; every other names its own file.
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
    if (building !== "") rmSync(building, { force: true });
  }
}

// `fishc build --npm`: a ready-to-publish npm package for a Fish file's exports, with a prebuilt
// Node-API addon for the host platform, TypeScript declarations, CommonJS and ESM loaders, and
// optional per-platform sub-package scaffolds. Gives the exit code.
/** @throws {IoError} */
function buildNpm(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
  debug: boolean,
  npmName: string | undefined,
  npmVersion: string | undefined,
  platformPkg: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  let pkgName = npmName;
  let pkgVersion = npmVersion;
  let description: string | undefined = undefined;
  let license: string | undefined = undefined;
  let repository: string | undefined = undefined;
  const manifestPath = findManifest(dirname(resolve(file)));
  if (manifestPath !== undefined) {
    try {
      const m = loadManifest(manifestPath!);
      if (pkgName === undefined) pkgName = m.name;
      if (pkgVersion === undefined) pkgVersion = m.version;
      description = m.description;
      license = m.license;
      repository = m.repository;
    } catch (_e) {
      // A standalone file outside a valid fish.toml falls back to its own stem and default version.
    }
  }
  const name = pkgName ?? stem(file).toLowerCase();
  if (!validNpmName(name)) {
    console.error(
      `fishc build --npm: '${name}' is not a valid npm package name; pass a lowercase name or @scope/name with --npm-name`,
    );
    return 1;
  }
  const version = (pkgVersion ?? "0.1.0").trim();
  if (version === "") {
    console.error(
      "fishc build --npm: '--npm-version' must be a non-empty version string",
    );
    return 1;
  }
  const platform = process.platform;
  const arch = process.arch;
  const outDir = resolve(
    out ?? join(dirname(file), `${binaryNameOf(name)}-npm`),
  );
  const addonPath = join(outDir, prebuildRelPath(name, platform, arch));
  const dir = scratchDir("fishc-npm-");
  const entry = join(dir, "addon.fsh");
  try {
    const from = relative(dir, resolve(file));
    const made = addonOf(src, from.startsWith(".") ? from : `./${from}`);
    writeFileSync(entry, made.fish);
    writeFileSync(join(dir, "glue.fsh"), made.glue);
    mkdirSync(dirname(addonPath), { recursive: true });
    const built = buildLibrary(
      session,
      entry,
      addonPath,
      "shared",
      release,
      "unwind",
      [],
      hostTarget(),
      debug,
      join(dir, "glue.fsh"),
    );
    for (const w of built.warnings)
      console.error(painted(w, file, src, "warning"));
    const meta: NpmPackageMeta = {
      name,
      version,
      description,
      license,
      repository,
      platform,
      arch,
      platformPkg,
    };
    writeNpmPackage(outDir, meta, made.dts, NPM_PLATFORMS);
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// `fishc build --python`: the file's exports as a CPython extension module on the stable ABI,
// `<name>.abi3.so` beside it unless `out` says where, with the `<name>.pyi` stub beside that. The
// module is named by the output's file name up to its first dot. Gives the exit code.
/** @throws {IoError} */
function buildPython(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
  debug: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  const output =
    out ?? join(dirname(file), `${basename(file, ".fsh")}.abi3.so`);
  const module = basename(output).split(".")[0]!;
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(module)) {
    console.error(
      `fishc build: a Python module's name is an identifier, which '${module}' isn't; rename the file or name the module with -o <name>.abi3.so`,
    );
    return 1;
  }
  const dir = scratchDir("fishc-python-");
  const entry = join(dir, "python.fsh");
  try {
    const from = relative(dir, resolve(file));
    const made = pythonOf(
      src,
      from.startsWith(".") ? from : `./${from}`,
      module,
    );
    writeFileSync(entry, made.fish);
    writeFileSync(join(dir, "glue.fsh"), made.glue);
    writeFileSync(join(dir, "shim.c"), PYTHON_SHIM_C);
    const warnings = buildLibrary(
      session,
      entry,
      resolve(output),
      "shared",
      release,
      "unwind",
      [],
      hostTarget(),
      debug,
      join(dir, "glue.fsh"),
      [],
      join(dir, "shim.c"),
    ).warnings;
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    writeFileSync(join(dirname(output), `${module}.pyi`), made.pyi);
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// Runs `pg_config <flag>` and returns its trimmed stdout, or undefined on failure.
function pgConfigQuery(pgConfig: string, flag: string): string | undefined {
  const res = spawnSync(pgConfig, [flag]);
  if (res.status !== 0) return undefined;
  return new TextDecoder().decode(res.stdout).trim();
}

// Splits `pg_config --cppflags` into individual compiler flags, skipping any `-isysroot <dir>`
// whose SDK path does not exist on the host.
function pgCppFlags(raw: string): string[] {
  let parts = raw
    .split(/\s+/)
    .map((s) => s.trim())
    .filter((s) => s.length > 0);
  let out: string[] = [];
  let i: usize = 0;
  while (i < parts.length) {
    const token = parts[i]!;
    if (token === "-isysroot" && i + 1 < parts.length) {
      const sdk = parts[i + 1]!;
      if (existsSync(sdk)) {
        out.push(token);
        out.push(sdk);
      }
      i += 2;
      continue;
    }
    out.push(token);
    i++;
  }
  return out;
}

// `fishc build --pg-extension`: builds a PostgreSQL C extension from a Fish file's `@pg` or
// exported functions, writing `<name>.dylib` (or `<name>.so`), `<name>.control`, and
// `<name>--<version>.sql` into `out` (or beside `file` when omitted). Gives the exit code.
/** @throws {IoError} */
function buildPgExtension(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
  debug: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  const outDir = resolve(out ?? dirname(file));
  const extName = basename(file, ".fsh");
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(extName)) {
    console.error(
      `fishc build: a Postgres extension name must be a SQL identifier, which '${extName}' isn't; rename the file`,
    );
    return 1;
  }

  let version = "0.1.0";
  const manifestFile = findManifest(dirname(resolve(file)));
  if (manifestFile !== undefined) {
    try {
      const m = loadManifest(manifestFile!);
      if (m.version.length > 0) version = m.version;
    } catch {
      // Keep default version when no valid manifest version is present.
    }
  }

  let glueFlags: string[] = [];
  let bundleLoader: string | undefined = undefined;
  const customInclude = process.env.FISH_PG_INCLUDEDIR;
  if (customInclude !== undefined && customInclude!.trim().length > 0) {
    glueFlags.push(`-I${customInclude!.trim()}`);
  } else {
    const pgConfig = which("pg_config");
    if (pgConfig === undefined) {
      console.error(
        "fishc build: '--pg-extension' needs Postgres server headers from 'pg_config' on PATH (or set FISH_PG_INCLUDEDIR to a Postgres server include directory)",
      );
      return 1;
    }
    const incServer = pgConfigQuery(pgConfig!, "--includedir-server");
    if (incServer === undefined || incServer!.length === 0) {
      console.error(
        "fishc build: 'pg_config --includedir-server' failed; install PostgreSQL server development headers",
      );
      return 1;
    }
    glueFlags.push(`-I${incServer!}`);
    const cpp = pgConfigQuery(pgConfig!, "--cppflags");
    if (cpp !== undefined && cpp!.length > 0) {
      for (const f of pgCppFlags(cpp!)) glueFlags.push(f);
    }
    if (process.platform === "darwin") {
      const binDir = pgConfigQuery(pgConfig!, "--bindir");
      if (binDir !== undefined && binDir!.length > 0) {
        const pgBin = join(binDir!, "postgres");
        if (existsSync(pgBin)) bundleLoader = pgBin;
      }
    }
  }

  const dir = scratchDir("fishc-pg-");
  const entry = join(dir, "pgext.fsh");
  const gluePath = join(dir, "pgext_glue.c");
  try {
    mkdirSync(outDir, { recursive: true });
    const from = relative(dir, resolve(file));
    const made = pgExtensionOf(
      src,
      from.startsWith(".") ? from : `./${from}`,
      extName,
      version,
    );
    writeFileSync(entry, made.fish);
    writeFileSync(gluePath, made.glue);
    const suffix = process.platform === "darwin" ? "dylib" : "so";
    const libPath = join(outDir, `${extName}.${suffix}`);
    const warnings = buildLibrary(
      session,
      entry,
      libPath,
      "shared",
      release,
      "unwind",
      [],
      hostTarget(),
      debug,
      gluePath,
      glueFlags,
      undefined,
      PG_PANIC_HOOK,
      bundleLoader,
    ).warnings;
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    writeFileSync(join(outDir, `${extName}.control`), made.control);
    writeFileSync(join(outDir, `${extName}--${version}.sql`), made.sql);
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// `fishc build --islands`: compiles `@client`-decorated JSX components via the JS backend
// (`src/jsgen.fsh`) into browser ESM modules paired with a lightweight hydration runtime,
// TypeScript declarations, and an HTML host shell.
/** @throws {IoError} */
export function buildIslands(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  const name = basename(file, ".fsh");
  const outDir = resolve(out ?? join(dirname(resolve(file)), `${name}-islands`));
  const dir = scratchDir("fishc-islands-");
  const entry = join(dir, "islands_entry.fsh");
  try {
    const from = relative(dir, resolve(file));
    const specifier = from.startsWith(".") ? from : `./${from}`;
    const bundle = islandsBundleOf(src, specifier, name);
    writeFileSync(entry, bundle.entryFish);

    let compilation = newCompilation(plain(session));
    compilation.session.build = buildFor(
      compilation.session.build,
      "js",
      release,
    );
    let looked: string[] = [];
    const none = new Set<string>();
    const made = checkedSource(
      compilation,
      entry,
      bundle.entryFish,
      none,
      looked,
    );
    const sources = [...made.loaded.sources];
    const names = copyNames(made.checked.tables.names);
    let warnings = [...made.checked.warnings];
    let module: JsModule;
    const jsRelease = !(
      made.checked.tables.session.build?.overflowChecks ?? !release
    );
    try {
      module = jsModule(made.checked, {
        src: bundle.entryFish,
        file: entry,
        sources: [...sources],
        release: jsRelease,
        library: true,
      });
    } catch (e) {
      throw sourced(e, names, sources);
    }
    for (const w of module.warnings) warnings.push(w.clone());

    mkdirSync(outDir, { recursive: true });
    writeFileSync(join(outDir, bundle.componentsFile), module.js);
    writeFileSync(join(outDir, bundle.jsFile), bundle.runtimeJs);
    writeFileSync(join(outDir, bundle.dtsFile), bundle.dts);
    writeFileSync(join(outDir, bundle.htmlFile), bundle.html);
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    console.log(outDir);
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// `fishc build --wasm-ui`: compiles a Fish UI / JSX component into a WebAssembly reactor `.wasm`
// module paired with a browser ES module DOM bridge, TypeScript declarations, and an HTML host.
/** @throws {IoError} */
export function buildWasmUi(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
  size: boolean,
  debug: boolean,
  sysroot: string | undefined,
): i64 {
  const src = readFileSync(file, "utf8");
  const name = basename(file, ".fsh");
  const outDir = resolve(out ?? join(dirname(resolve(file)), `${name}-ui`));
  const dir = scratchDir("fishc-wasm-ui-");
  const entry = join(dir, "component.fsh");
  try {
    let target = resolveTarget("wasm32-wasip1", sysroot);
    target.size = size;
    const from = relative(dir, resolve(file));
    const made = wasmUiOf(
      src,
      from.startsWith(".") ? from : `./${from}`,
      packageName(file),
      name,
    );
    writeFileSync(entry, made.component.fish);
    const glue = join(dir, "glue.fsh");
    writeFileSync(glue, made.component.glue);
    const shim = join(dir, "shim.c");
    writeFileSync(shim, made.component.shim);
    mkdirSync(outDir, { recursive: true });
    const wasmOut = join(outDir, made.wasmFile);
    const warnings = linkedReactor(
      session,
      entry,
      wasmOut,
      glue,
      shim,
      release,
      target,
      debug,
    );
    writeFileSync(join(outDir, made.jsFile), made.js);
    writeFileSync(join(outDir, made.dtsFile), made.dts);
    writeFileSync(join(outDir, made.htmlFile), made.html);
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    console.log(outDir);
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// `fishc build --target wasm32-wasip2`: the file's `@component.export` classes as a WebAssembly
// component, importing its `@component.import` interfaces, `<name>.wasm` unless `out` says where,
// with the WIT it is typed by beside it, `.wit` in place of `.wasm`. The file's exports are a
// library of a generated entry, linked with its C glue as a WASI reactor, then embedded with the
// WIT and made a component by wasm-tools. Gives the exit code.
/** @throws {IoError} */
function buildComponent(
  session: BuildSession,
  file: string,
  out: string | undefined,
  release: boolean,
  debug: boolean,
  sysroot: string | undefined,
): i64 {
  const src = readFileSync(file, "utf8");
  const output = out ?? `${basename(file, ".fsh")}.wasm`;
  const dir = scratchDir("fishc-component-");
  const entry = join(dir, "component.fsh");
  try {
    const target = resolveTarget("wasm32-wasip2", sysroot);
    const from = relative(dir, resolve(file));
    const made = componentOf(
      src,
      from.startsWith(".") ? from : `./${from}`,
      packageName(file),
      basename(file, ".fsh"),
    );
    writeFileSync(entry, made.fish);
    const glue = join(dir, "glue.fsh");
    writeFileSync(glue, made.glue);
    const shim = join(dir, "shim.c");
    writeFileSync(shim, made.shim);
    const wit = join(dir, "world.wit");
    writeFileSync(wit, made.wit);
    const core = join(dir, "core.wasm");
    const embedded = join(dir, "embedded.wasm");
    const warnings = linkedReactor(
      session,
      entry,
      core,
      glue,
      shim,
      release,
      target,
      debug,
    );
    run([
      "wasm-tools",
      "component",
      "embed",
      wit,
      "--world",
      made.world,
      core,
      "-o",
      embedded,
    ]);
    run(["wasm-tools", "component", "new", embedded, "-o", output]);
    writeFileSync(
      `${output.endsWith(".wasm") ? output.slice(0, -5) : output}.wit`,
      made.wit,
    );
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// A library of `file` linked with the C `glue` into the core module of a component, `out`: a WASI
// reactor, whose `_initialize` sets the program's constants up and whose exports the glue names.
/** @throws {CompileError | Error | IoError | JsonError} */
function linkedReactor(
  session: BuildSession,
  file: string,
  out: string,
  glue: string,
  shim: string,
  release: boolean,
  target: Target,
  debug: boolean,
): CompileError[] {
  const src = readFileSync(file, "utf8");
  let { core, caches } = apart(session);
  core.build = buildFor(core.build, target.triple, release);
  let looked: string[] = [];
  const made = compiledIn(
    newCompilation(core),
    src,
    file,
    release,
    "abort",
    true,
    false,
    debug,
    looked,
  );
  const glueSrc = readFileSync(glue, "utf8");
  let glueCore = newSession();
  glueCore.build = buildFor(glueCore.build, target.triple, release);
  let glueLooked: string[] = [];
  const glueMade = compiledIn(
    newCompilation(glueCore),
    glueSrc,
    glue,
    release,
    "abort",
    true,
    false,
    debug,
    glueLooked,
  );
  const glueIr = `${glue}.ll`;
  writeFileSync(glueIr, glueMade.ir.join("\n"));
  const pieces: Ref<string[]> = made.ir;
  if (rustShim(made.loaded.rust, made.checked) !== undefined)
    refuseForeignRust(target);
  let building = together(newSession(), caches);
  let objects: string[] = [];
  for (const o of cachedObjects(
    building,
    runtimeUnits(pieces, release, false, copyTarget(target), false, false, []),
  ))
    objects.push(o);
  for (const o of mathObjects(building, [...target.compile])) objects.push(o);
  const g: string[] = debug ? ["-g"] : [];
  run(
    [
      target.cc ?? "clang",
      ...target.compile,
      ...target.link,
      "-mexec-model=reactor",
      "-x",
      "ir",
      "-",
      glueIr,
      "-x",
      "c",
      shim,
      "-x",
      "none",
      ...objects,
      "-o",
      out,
      ...optimization(release, target),
      ...g,
      "-lm",
      ...runtimeLinks(pieces, target),
    ],
    pieces.join("\n"),
  );
  return made.checked.warnings;
}

// The name of the package holding `file`, or the file's own name when it is in none.
function packageName(file: string): string {
  const manifest = findManifest(dirname(resolve(file)));
  if (manifest === undefined) return basename(file, ".fsh");
  try {
    return loadManifest(manifest).name;
  } catch (_e) {
    return basename(file, ".fsh");
  }
}

// `fishc wit`: the WIT a wasm32-wasip2 build of `file` writes beside the component.
function witFile(file: string): never {
  if (!file.endsWith(".fsh")) fail(`fishc wit: '${file}' isn't a .fsh file`);
  if (!existsSync(file)) fail(`fishc wit: '${file}' doesn't exist`);
  let src = "";
  try {
    src = readFileSync(file, "utf8");
    process.stdout.write(
      componentOf(src, file, packageName(file), basename(file, ".fsh")).wit,
    );
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error(`fishc wit: ${(e as { message: string }).message}`);
    process.exit(1);
  }
  return process.exit(0);
}

// `fishc build --app`: packages a Fish HTTP/JSX server binary together with a native system
// webview launcher (macOS .app bundle with WKWebView, Linux WebKitGTK, or Windows WebView2).
/** @throws {IoError} */
function buildDesktopApp(
  session: BuildSession,
  file: string,
  manifest: Ref<Manifest | undefined>,
  out: string | undefined,
  release: boolean,
  debug: boolean,
): i64 {
  const src = readFileSync(file, "utf8");
  const spec = resolveAppSpec(file, manifest);
  const bundle = desktopBundleOf(spec);
  const dir = scratchDir("fishc-desktop-");
  try {
    let warnings: CompileError[];
    if (process.platform === "darwin") {
      const bundleDir =
        out !== undefined
          ? out.endsWith(".app")
            ? resolve(out)
            : join(resolve(out), `${spec.name}.app`)
          : join(dirname(resolve(file)), `${spec.name}.app`);
      const contentsDir = join(bundleDir, "Contents");
      const macosDir = join(contentsDir, "MacOS");
      const resourcesDir = join(contentsDir, "Resources");
      mkdirSync(macosDir, { recursive: true });
      mkdirSync(resourcesDir, { recursive: true });
      writeFileSync(join(contentsDir, "Info.plist"), bundle.infoPlist);
      if (spec.icon !== undefined) {
        const iconBase =
          manifest !== undefined ? manifest!.dir : dirname(resolve(file));
        const iconSrc = join(iconBase, spec.icon!);
        if (existsSync(iconSrc)) {
          writeFileSync(
            join(resourcesDir, basename(spec.icon!)),
            readFileSync(iconSrc),
          );
        }
      }
      const serverOut = join(macosDir, `${spec.name}-server`);
      warnings = build(
        session,
        file,
        serverOut,
        release,
        "unwind",
        [],
        hostTarget(),
        false,
        debug,
      );
      const hostSrc = join(dir, "host.m");
      writeFileSync(hostSrc, bundle.macosHostM);
      const hostOut = join(macosDir, spec.name);
      let ccArgs: string[] = [
        "clang",
        "-fobjc-arc",
        release ? "-O2" : "-O0",
      ];
      if (debug) ccArgs.push("-g");
      ccArgs.push(hostSrc);
      ccArgs.push("-framework");
      ccArgs.push("Cocoa");
      ccArgs.push("-framework");
      ccArgs.push("WebKit");
      ccArgs.push("-o");
      ccArgs.push(hostOut);
      run(ccArgs);
      console.log(bundleDir);
    } else if (process.platform === "linux") {
      const outDir = resolve(
        out ?? join(dirname(resolve(file)), `${spec.name}-app`),
      );
      mkdirSync(outDir, { recursive: true });
      const serverOut = join(outDir, `${spec.name}-server`);
      warnings = build(
        session,
        file,
        serverOut,
        release,
        "unwind",
        [],
        hostTarget(),
        false,
        debug,
      );
      writeFileSync(join(outDir, `${spec.name}.desktop`), bundle.linuxDesktopEntry);
      const hostSrc = join(dir, "host.c");
      writeFileSync(hostSrc, bundle.linuxHostC);
      let pkgFlags: string[] | undefined = undefined;
      for (const pkg of ["webkit2gtk-4.1", "webkit2gtk-4.0"]) {
        const probe = spawnSync("pkg-config", ["--cflags", "--libs", pkg, "gtk+-3.0"]);
        if (probe.status === 0) {
          const raw = new TextDecoder().decode(probe.stdout).trim();
          if (raw !== "") {
            pkgFlags = raw.split(/\s+/).filter((s) => s !== "");
            break;
          }
        }
      }
      if (pkgFlags !== undefined) {
        let ccArgs: string[] = ["clang", "-pthread", release ? "-O2" : "-O0"];
        if (debug) ccArgs.push("-g");
        ccArgs.push(hostSrc);
        ccArgs.push("-o");
        ccArgs.push(join(outDir, spec.name));
        for (const f of pkgFlags!) ccArgs.push(f);
        run(ccArgs);
      } else {
        writeFileSync(join(outDir, `${spec.name}-host.c`), bundle.linuxHostC);
      }
      console.log(outDir);
    } else {
      const outDir = resolve(
        out ?? join(dirname(resolve(file)), `${spec.name}-app`),
      );
      mkdirSync(outDir, { recursive: true });
      const serverOut = join(outDir, `${spec.name}-server.exe`);
      warnings = build(
        session,
        file,
        serverOut,
        release,
        "unwind",
        [],
        hostTarget(),
        false,
        debug,
      );
      writeFileSync(join(outDir, `${spec.name}-host.cpp`), bundle.windowsHostCpp);
      console.log(outDir);
    }
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    return 0;
  } catch (e) {
    if (e instanceof CompileError) console.error(painted(e, file, src));
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// `fishc build --mobile ios|android|react-native`: the file's exports as a module an app calls, in
// `<name>-<platform>` beside it unless `out` says where. A panic aborts, since unwinding into Swift
// or JNI frames is undefined. Gives the exit code.
/** @throws {IoError} */
function buildMobile(
  fresh: () => BuildSession,
  file: string,
  platform: string,
  out: string | undefined,
  release: boolean,
  debug: boolean,
  sysroot: string | undefined,
): i64 {
  const src = readFileSync(file, "utf8");
  const name = stem(file);
  const output = resolve(out ?? join(dirname(file), `${name}-${platform}`));
  const dir = scratchDir("fishc-mobile-");
  const entry = join(dir, "mobile.fsh");
  try {
    const from = relative(dir, resolve(file));
    const made = mobileOf(src, from.startsWith(".") ? from : `./${from}`, name);
    writeFileSync(entry, made.fish);
    mkdirSync(output, { recursive: true });
    const type = typeName(name);
    writeFileSync(join(output, `${type}.h`), made.header);
    let warnings: CompileError[] = [];
    if (platform === "ios")
      warnings = buildIos(fresh, entry, dir, output, made, release, debug);
    else if (platform === "android")
      warnings = buildAndroid(
        fresh,
        entry,
        dir,
        output,
        made,
        release,
        debug,
        sysroot,
      );
    else {
      writeFileSync(join(output, `Native${type}.ts`), made.spec);
      writeFileSync(join(output, `Native${type}Module.h`), made.module);
    }
    for (const w of warnings) console.error(painted(w, file, src, "warning"));
    return 0;
  } catch (e) {
    if (e instanceof CompileError)
      console.error(
        existsSync(entry)
          ? painted(e, entry, readFileSync(entry, "utf8"))
          : painted(e, file, src),
      );
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// The iOS SDK `sdk` names, iphoneos or iphonesimulator, as Xcode has it.
/** @throws {Error | IoError} */
function iosSdk(sdk: string): string {
  const missing =
    "fishc build: building for iOS needs Xcode with its iOS SDKs; install Xcode, then run 'sudo xcode-select -s /Applications/Xcode.app'";
  if (process.platform !== "darwin" || which("xcrun") === null)
    throw new Error(missing);
  const found = spawnSync("xcrun", ["--sdk", sdk, "--show-sdk-path"]);
  const path = new TextDecoder().decode(found.stdout).trim();
  if (found.status !== 0 || path === "") throw new Error(missing);
  return path;
}

// A static library for the device and one for the simulator on both CPUs, joined as
// `<Name>.xcframework` with the header and a module map, and the Swift wrapper beside it.
/** @throws {CompileError | Error | IoError | JsonError} */
function buildIos(
  fresh: () => BuildSession,
  entry: string,
  dir: string,
  output: string,
  made: Ref<Mobile>,
  release: boolean,
  debug: boolean,
): CompileError[] {
  const type = typeName(made.name);
  const lib = `lib${made.name}.a`;
  const glue = join(dir, "glue.fsh");
  writeFileSync(glue, made.glue);
  const slices: [string, string, string][] = [
    ["arm64-apple-ios13.0", "iphoneos", "device"],
    ["arm64-apple-ios13.0-simulator", "iphonesimulator", "sim-arm64"],
    ["x86_64-apple-ios13.0-simulator", "iphonesimulator", "sim-x86_64"],
  ];
  let warnings: CompileError[] = [];
  for (const [triple, sdk, slice] of slices) {
    const root = iosSdk(sdk);
    mkdirSync(join(dir, slice));
    const target: Target = {
      triple,
      compile: ["-target", triple, "-isysroot", root, "-Wno-override-module"],
      link: [],
      ar: "ar",
    };
    warnings = buildLibrary(
      fresh(),
      entry,
      join(dir, slice, lib),
      "static",
      release,
      "abort",
      [],
      target,
      debug,
      glue,
    ).warnings;
  }
  mkdirSync(join(dir, "sim"));
  run([
    "lipo",
    "-create",
    join(dir, "sim-arm64", lib),
    join(dir, "sim-x86_64", lib),
    "-output",
    join(dir, "sim", lib),
  ]);
  const headers = join(dir, "headers");
  mkdirSync(headers);
  writeFileSync(join(headers, `${type}.h`), made.header);
  writeFileSync(join(headers, "module.modulemap"), made.modulemap);
  const framework = join(output, `${type}.xcframework`);
  rmSync(framework, { recursive: true, force: true });
  run([
    "xcodebuild",
    "-create-xcframework",
    "-library",
    join(dir, "device", lib),
    "-headers",
    headers,
    "-library",
    join(dir, "sim", lib),
    "-headers",
    headers,
    "-output",
    framework,
  ]);
  writeFileSync(join(output, `${type}.swift`), made.swift);
  return warnings;
}

// Orders NDK versions like 27.1.12297006 by their numbers.
function newerNdk(a: string, b: string): i64 {
  const x = a.split(".").map((p) => Number(p));
  const y = b.split(".").map((p) => Number(p));
  for (let i = 0; i < x.length && i < y.length; i++)
    if (x[i]! !== y[i]!) return y[i]! > x[i]! ? 1 : -1;
  return (y.length as i64) - (x.length as i64);
}

// The NDK's clang: from `--sysroot`, ANDROID_NDK_HOME, or the newest NDK in the Android SDK.
/** @throws {Error | IoError} */
function ndkClang(given: string | undefined): string {
  const install =
    "install one with Android Studio's SDK Manager or 'sdkmanager \"ndk;<version>\"', or give its directory with --sysroot <dir> or ANDROID_NDK_HOME";
  let ndk = given ?? process.env.ANDROID_NDK_HOME ?? "";
  if (ndk === "") {
    const home = process.env.HOME ?? "";
    const sdk =
      process.env.ANDROID_HOME ??
      (process.platform === "darwin"
        ? join(home, "Library", "Android", "sdk")
        : join(home, "Android", "Sdk"));
    let versions: string[] = existsSync(join(sdk, "ndk"))
      ? readdirSync(join(sdk, "ndk")).filter((v) => /^\d+(\.\d+)*$/.test(v))
      : [];
    versions.sort(newerNdk);
    if (versions.length === 0)
      throw new Error(
        `fishc build: building for Android needs the Android NDK, and ${join(sdk, "ndk")} has none; ${install}`,
      );
    ndk = join(sdk, "ndk", versions[0]!);
  }
  const host = process.platform === "darwin" ? "darwin-x86_64" : "linux-x86_64";
  const clang = join(
    resolve(ndk),
    "toolchains",
    "llvm",
    "prebuilt",
    host,
    "bin",
    "clang",
  );
  if (!existsSync(clang))
    throw new Error(
      `fishc build: ${resolve(ndk)} isn't an Android NDK for this machine: it has no ${clang}; ${install}`,
    );
  return clang;
}

// A shared library per ABI under `jniLibs`, built by the NDK's clang for API 28 with the JNI glue,
// and the Kotlin wrapper beside them. Bionic has getentropy and posix_spawn, which the runtime
// calls, from API 28.
/** @throws {CompileError | Error | IoError | JsonError} */
function buildAndroid(
  fresh: () => BuildSession,
  entry: string,
  dir: string,
  output: string,
  made: Ref<Mobile>,
  release: boolean,
  debug: boolean,
  sysroot: string | undefined,
): CompileError[] {
  const clang = ndkClang(sysroot);
  const glue = join(dir, "jni.fsh");
  const shim = join(dir, "jni_shim.c");
  writeFileSync(glue, made.jni);
  writeFileSync(shim, JNI_SHIM_C);
  const abis: [string, string, string[]][] = [
    ["aarch64-linux-android28", "arm64-v8a", ["-fno-global-isel"]],
    ["x86_64-linux-android28", "x86_64", []],
  ];
  let warnings: CompileError[] = [];
  for (const [triple, abi, extra] of abis) {
    const at = join(output, "jniLibs", abi);
    mkdirSync(at, { recursive: true });
    let session = fresh();
    session.cc = clang;
    const target: Target = {
      triple,
      compile: ["-target", triple, "-Wno-override-module", ...extra],
      link: [],
      ar: "ar",
      cc: clang,
    };
    warnings = buildLibrary(
      session,
      entry,
      join(at, `lib${made.name}.so`),
      "shared",
      release,
      "abort",
      [],
      target,
      debug,
      glue,
      [],
      shim,
    ).warnings;
  }
  writeFileSync(join(output, `${typeName(made.name)}.kt`), made.kotlin);
  return warnings;
}

// Runs `binary` with `args` on this process's standard streams, giving its exit code, or 128 plus
// the signal's number when a signal ended it, as a shell reports it.
function ranProgram(
  binary: string,
  args: Ref<string[]>,
  cwd: string = process.cwd(),
): i64 {
  const ran = spawnSync(binary, args.clone(), {
    cwd,
    stdio: "inherit",
  });
  const signal = ran.signal;
  const found =
    signal === null
      ? undefined
      : Object.entries(constants.signals).find(([name]) => name === signal);
  return ran.status ?? 128 + (found === undefined ? 0 : found[1]);
}

// The `[scripts]` entry called `name` in the manifest at or above the working directory, with the
// directory it runs in. Only the TOML is read, so a workspace root with no [package] has scripts too.
/** @throws {IoError} */
function scriptCalled(
  name: string,
): { script: Script; dir: string } | undefined {
  const found = findManifest(process.cwd());
  if (found === undefined) return undefined;
  const src = readFileSync(found!, "utf8");
  try {
    const script = scriptsIn(parseToml(src)).find((s) => s.name === name);
    return script === undefined
      ? undefined
      : { script: script!.clone(), dir: dirname(found!) };
  } catch (e) {
    console.error(painted(e, relative(process.cwd(), found!), src));
    return process.exit(1);
  }
}

// Runs a script as npm does: by the shell, in the package's directory, with `args` appended, each
// passed as one word through "$@" rather than quoted into the command.
function ranScript(
  called: Ref<{ script: Script; dir: string }>,
  args: Ref<string[]>,
): i64 {
  console.error(`$ ${called.script.command}`);
  return ranProgram(
    "sh",
    ["-c", `${called.script.command} "$@"`, "sh", ...args],
    called.dir,
  );
}

// The cached binary for `script` when the script, what it imports and fishc are all as they were
// when it was built, else a fresh build kept for the next run; undefined, with why printed, when it
// doesn't build.
/** @throws {IoError} */
function scriptBinary(script: string): string | undefined {
  const cached = cachedScript(script);
  if (cached !== undefined) return cached;
  let temp = "";
  try {
    temp = scriptBuildPath(script);
    let looked: string[] = [];
    const made = built(
      sessionWith(false, false, false),
      script,
      temp,
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      false,
      looked,
    );
    for (const w of made.warnings)
      console.error(
        painted(w, script, readFileSync(script, "utf8"), "warning"),
      );
    return keepScript(script, temp, looked);
  } catch (e) {
    if (e instanceof CompileError)
      console.error(painted(e, script, readFileSync(script, "utf8")));
    else console.error((e as { message: string }).message);
    if (temp !== "") rmSync(temp, { force: true });
    return undefined;
  }
}

// `fishc fuzz routes`: the program built with a serve that fuzzes the handler it is given, run with
// the runs and seed in its environment. Its exit code is the report's: 1 when a route failed.
/** @throws {IoError} */
function fuzzRoutesOf(
  session: BuildSession,
  entry: string,
  runs: usize | undefined,
  seed: u64 | undefined,
): i64 {
  let env: string[] = [];
  if (runs !== undefined) env.push(`FISH_FUZZ_RUNS=${runs}`);
  if (seed !== undefined) env.push(`FISH_FUZZ_SEED=${seed}`);
  return builtAndRun(
    session,
    entry,
    { triple: "", release: false, flags: [], fuzzRoutes: true },
    env,
    "fuzz routes",
  );
}

// The program at `entry` built as `info` says, in a scratch directory, and run there with `env`'s
// NAME=value pairs added to its environment; its exit code, or 1 when it doesn't build.
/** @throws {IoError} */
function builtAndRun(
  session: BuildSession,
  entry: string,
  info: BuildInfo,
  env: Ref<string[]>,
  command: string,
): i64 {
  if (!existsSync(entry) || !statSync(entry).isFile())
    fail(`fishc ${command}: can't find file '${entry}'`);
  const scratch = scratchDir("fishc-run-");
  const binary = join(scratch, stem(entry));
  let building = session;
  let made = info;
  if (building.build !== undefined)
    made.flags = flagsCopy(building.build!.flags);
  building.build = made;
  // A check or build kept from an ordinary build has the ordinary serve, so none is read or kept.
  building.checkCache = false;
  try {
    for (const w of build(building, entry, binary))
      console.error(painted(w, entry, readFileSync(entry, "utf8"), "warning"));
    return ranProgram("/usr/bin/env", [...env, binary]);
  } catch (e) {
    if (e instanceof CompileError)
      console.error(painted(e, entry, readFileSync(entry, "utf8")));
    else console.error((e as { message: string }).message);
    return 1;
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

// The file a command names, or the entry of the package it runs in.
function entryOf(named: string | undefined, command: string): string {
  if (named !== undefined) return named!;
  const found =
    findManifest(process.cwd()) ??
    fail(
      `fishc ${command}: no ${MANIFEST} here or in any directory above; give the program's .fsh file`,
    );
  try {
    const manifest = loadManifest(found!, "entry");
    return relative(process.cwd(), join(manifest.dir, manifest.entry));
  } catch (e) {
    return fail(`fishc ${command}: ${(e as { message: string }).message}`);
  }
}

// `fishc proxy`: the program served with its routers forwarding every request no route takes to
// the service at `fallback`, so a port can take over that service one route at a time. With
// `shadow`, the service answers everything and the read-only requests are compared with the port's.
/** @throws {IoError} */
function proxyOf(
  session: BuildSession,
  entry: string,
  fallback: string,
  shadow: boolean,
): i64 {
  let env = [`FISH_PROXY_FALLBACK=${fallback}`];
  if (shadow) env.push("FISH_PROXY_SHADOW=1");
  return builtAndRun(
    session,
    entry,
    { triple: "", release: false, flags: [], proxy: true },
    env,
    "proxy",
  );
}

// `fishc script.fsh args...`, from the cached binary when it is current.
/** @throws {IoError} */
function runScript(script: string, args: Ref<string[]>): i64 {
  const binary = scriptBinary(script);
  return binary === undefined ? 1 : ranProgram(binary!, args);
}

// `fishc run -e '<code>'`: the snippet's program written under the cache at a path named by the
// snippet's text and run as a script, so the same text runs again from the binary kept for it.
/** @throws {IoError} */
function runEval(code: string, args: Ref<string[]>): i64 {
  let source: string;
  try {
    source = evalProgram(code);
  } catch (e) {
    console.error(painted(e, "<eval>", code));
    return 1;
  }
  const script = join(cacheDir(), "eval", `${sha256(code).slice(0, 16)}.fsh`);
  try {
    mkdirSync(dirname(script), { recursive: true });
    if (!existsSync(script) || readFileSync(script, "utf8") !== source)
      writeFileSync(script, source);
  } catch (e) {
    fail(
      `fishc run -e: can't write the snippet's program: ${(e as { message: string }).message}`,
    );
  }
  return runScript(script, args);
}

// A site's program built as a script, or undefined, with why printed, when it doesn't build.
function siteBinary(script: string): string | undefined {
  try {
    return scriptBinary(script);
  } catch (e) {
    console.error(`fishc site: ${(e as { message: string }).message}`);
    return undefined;
  }
}

// What `fishc db <command>`'s program prints reading the database `url`: its columns, or with
// `views` its views' names. The program is kept under the cache, so only the first read builds it.
/** @throws {IoError} */
function dbRead(command: string, url: string, views: boolean): string {
  if (dialectOf(url) === "sqlite" && !existsSync(url))
    fail(
      `fishc db ${command}: there's no SQLite database at '${url}'; give the path of one, or a postgres:// URL`,
    );
  const script = join(cacheDir(), "db", "pull.fsh");
  try {
    mkdirSync(dirname(script), { recursive: true });
    if (!existsSync(script) || readFileSync(script, "utf8") !== PULL_PROGRAM)
      writeFileSync(script, PULL_PROGRAM);
  } catch (e) {
    fail(
      `fishc db ${command}: can't write the program that reads the database: ${(e as { message: string }).message}`,
    );
  }
  const binary = scriptBinary(script);
  if (binary === undefined)
    fail(
      `fishc db ${command}: the program that reads the database didn't build`,
    );
  const ran = spawnSync(binary!, views ? [url, "views"] : [url]);
  const decoder = new TextDecoder();
  if (ran.status !== 0)
    fail(`fishc db ${command}: ${decoder.decode(ran.stderr).trim()}`);
  return decoder.decode(ran.stdout);
}

// `fishc db pull`: the tables of the database `url` names as Fish types, printed or written to `out`.
/** @throws {IoError} */
function dbPull(url: string, out: string | undefined): never {
  const read = dbRead("pull", url, false);
  let source: string;
  try {
    source = tableTypes(dialectOf(url), JSON.parse<DbColumn[]>(read));
    if (out === undefined) process.stdout.write(source);
    else writeFileSync(out!, source);
  } catch (e) {
    fail(`fishc db pull: ${(e as { message: string }).message}`);
  }
  return process.exit(0);
}

// One side of `fishc db diff`: a file of Fish table types when it ends in .fsh, else a database.
function diffSide(dialect: Dialect, side: string): Table[] {
  try {
    if (side.endsWith(".fsh"))
      return typeTables(dialect, side, readFileSync(side, "utf8"));
    let views: string[] = [];
    for (const v of JSON.parse<{ name: string }[]>(dbRead("diff", side, true)))
      views.push(v.name.clone());
    return databaseTables(
      JSON.parse<DbColumn[]>(dbRead("diff", side, false)),
      views,
    );
  } catch (e) {
    return fail(`fishc db diff: ${(e as { message: string }).message}`);
  }
}

// A y/N confirmation for `fishc db migrate`, asked on stderr and answered by one line of stdin.
function confirmMigrate(prompt: string): boolean {
  process.stderr.write(prompt);
  let line: u8[] = [];
  let byte = new Uint8Array(1);
  while (true) {
    let n: i64;
    try {
      n = readSync(0, byte, 0, 1, null);
    } catch (_e) {
      n = 0;
    }
    if (n <= 0) break;
    if (byte[0]! === 10) break;
    line.push(byte[0]!);
  }
  const said = new TextDecoder().decode(line).trim().toLowerCase();
  return said === "y" || said === "yes";
}

// A yes or no to `question`, asked on stderr and answered by a line of stdin, asked again until
// the answer is one; with no input left the diff stops, since guessing could drop a table's rows.
function answer(question: string): boolean {
  while (true) {
    process.stderr.write(`fishc db diff: ${question} [y/n] `);
    let line: u8[] = [];
    let byte = new Uint8Array(1);
    let ended = false;
    while (true) {
      let n: i64;
      try {
        n = readSync(0, byte, 0, 1, null);
      } catch (e) {
        n = 0;
      }
      if (n <= 0) {
        ended = true;
        break;
      }
      if (byte[0]! === 10) break;
      line.push(byte[0]!);
    }
    const said = new TextDecoder().decode(line).trim().toLowerCase();
    if (said === "y" || said === "yes") return true;
    if (said === "n" || said === "no") return false;
    if (ended) {
      process.stderr.write("\n");
      return fail(`fishc db diff: ${question} answer y or n on standard input`);
    }
  }
}

// `fishc db diff`: the SQL migrating a database from `from`'s tables to `to`'s, printed or written
// to `out`. The dialect is the databases' when either side is one, else `dialect`, Postgres unless given.
/** @throws {IoError} */
function dbDiff(
  from: string,
  to: string,
  dialect: string | undefined,
  out: string | undefined,
): never {
  if (dialect !== undefined && dialect !== "postgres" && dialect !== "sqlite")
    fail(
      `fishc db diff: '${dialect}' isn't a dialect; give postgres or sqlite`,
    );
  let chosen: Dialect = dialect === "sqlite" ? "sqlite" : "postgres";
  let databases: string[] = [];
  for (const side of [from, to])
    if (!side.endsWith(".fsh")) databases.push(side);
  if (databases.length > 0) {
    const found = dialectOf(databases[0]!);
    for (const d of databases)
      if (dialectOf(d) !== found)
        fail(
          "fishc db diff: one side is a Postgres database and the other a SQLite one; compare a database with table types, or two of one kind",
        );
    if (dialect !== undefined && dialect !== found)
      fail(
        `fishc db diff: --dialect ${dialect} doesn't match the ${found} database given`,
      );
    chosen = found;
  }
  const sql = diffSql(
    chosen,
    diffSide(chosen, from),
    diffSide(chosen, to),
    answer,
  );
  if (sql === "") {
    console.error("fishc db diff: no changes");
    return process.exit(0);
  }
  try {
    if (out === undefined) process.stdout.write(sql);
    else writeFileSync(out!, sql);
  } catch (e) {
    fail(`fishc db diff: ${(e as { message: string }).message}`);
  }
  return process.exit(0);
}

// The fishc release the package around the working directory pins with `toolchain`, when that
// isn't this fishc: fetched and checked the first time, as `fishc upgrade` fetches one. Undefined
// when nothing is pinned, this is the pinned version, a pinned fishc started this one, or the
// command is `upgrade`, which moves the global fishc whatever a package pins.
/** @throws {IoError} */
function pinnedFishc(): { version: string; binary: string } | undefined {
  if (Bun.argv.length > 2 && Bun.argv[2] === "upgrade") return undefined;
  const manifest = findManifest(process.cwd());
  if (manifest === undefined) return undefined;
  const src = readFileSync(manifest!, "utf8");
  let version: string | undefined = undefined;
  try {
    version = pinnedToolchain(src);
  } catch (e) {
    console.error(painted(e, manifest!, src));
    process.exit(1);
  }
  if (
    version === undefined ||
    version! === VERSION ||
    process.env.FISHC_TOOLCHAIN === version!
  )
    return undefined;
  try {
    return { version: version!, binary: toolchainBinary(version!) };
  } catch (e) {
    return fail(
      `fishc: ${manifest!} pins fishc ${version!}, which couldn't be installed: ${e.message}`,
    );
  }
}

// CLI command handler; runs alone and blocks no other task.
@allow("blocking")
/** @throws {Error | IoError | JsonError} */
async function main(): Promise<void> {
  const pinned = pinnedFishc();
  if (pinned !== undefined)
    process.exit(
      ranProgram("/usr/bin/env", [
        `FISHC_TOOLCHAIN=${pinned!.version}`,
        pinned!.binary,
        ...Bun.argv.slice(2),
      ]),
    );
  if (Bun.argv.length === 3 && Bun.argv[2] === "lsp") {
    await serveLsp();
    return;
  }
  if (
    Bun.argv.length === 5 &&
    Bun.argv[2] === "lsp" &&
    Bun.argv[3] === "--log"
  ) {
    await serveLsp(Bun.argv[4]);
    return;
  }
  if (Bun.argv.length === 3 && Bun.argv[2] === "mcp") {
    await serveMcp();
    return;
  }
  // `fishc script.fsh args...`, as a `#!/usr/bin/env fishc` line runs it: every argument after the
  // file is the script's, so none of them is read as fishc's own flag.
  if (
    Bun.argv.length > 2 &&
    Bun.argv[2]!.endsWith(".fsh") &&
    existsSync(Bun.argv[2]!)
  )
    process.exit(runScript(Bun.argv[2]!, Bun.argv.slice(3)));
  if (Bun.argv.length === 2) fail(overview());
  // Help and the version are looked for only before `--`, since what follows is the program's.
  let own: string[] = [];
  for (const a of Bun.argv.slice(2)) {
    if (a === "--") break;
    own.push(a);
  }
  if (own.length === 1 && (own[0]! === "--version" || own[0]! === "-V")) {
    console.log(`fishc ${VERSION}`);
    process.exit(0);
  }
  if (own.length === 1 && own[0]! === "--runtime-hash") {
    let hash = createHash("sha256");
    for (const part of [
      NATIVE,
      TLS_NATIVE,
      ZLIB_NATIVE,
      BROTLI_NATIVE,
      ZSTD_NATIVE,
      PIXELS_NATIVE,
      IMAGE_NATIVE,
      WASM_NATIVE,
      SQLITE_NATIVE,
      UNICODE_NATIVE,
      ZONES_NATIVE,
      JS_NATIVE,
      MATH_RUNTIME.join("\0"),
    ]) {
      hash.update(part);
      hash.update("\0");
    }
    console.log(hash.digest("hex"));
    process.exit(0);
  }
  if (
    own.length > 0 &&
    (own[0]! === "help" || own.some((a) => a === "--help" || a === "-h"))
  ) {
    // `fishc help --help` asks about help itself; `fishc --help` and `fishc help` for the list.
    let name: string | undefined = undefined;
    if (own[0]! !== "help") {
      if (!own[0]!.startsWith("-")) name = own[0];
    } else if (own.length > 1) name = own[1]!.startsWith("-") ? "help" : own[1];
    if (name === undefined) console.log(overview());
    else console.log(helpOf(name!) ?? fail(notACommand("fishc help:", name!)));
    process.exit(0);
  }
  // A bare `--lib` builds the default kind, a static library; `--release=size` is a release build
  // tuned for size. `fmt`'s and `lint`'s `--diff` take no value, unlike `bloat`'s and `allocs`', so
  // it is given as empty.
  const given = watchPaths(Bun.argv.slice(2));
  const formatting = ["fmt", "lint"].includes(
    given.find((a) => !a.startsWith("-")) ?? "",
  );
  // lint's --explain names a rule while build's takes no value, and one options table serves both.
  const linting = given.find((a) => !a.startsWith("-")) === "lint";
  const benching = given.find((a) => !a.startsWith("-")) === "bench";
  const envCmd = given.find((a) => !a.startsWith("-")) === "env";
  // build's --app is a boolean flag while trace-to-test's takes a file[:function] value.
  const building = given.find((a) => !a.startsWith("-")) === "build";
  // load's --json takes an output file path, while other commands' --json is a boolean flag.
  const loading = given.find((a) => !a.startsWith("-")) === "load";
  // db migrate's --status is a boolean flag while durable list's takes a status name.
  const dbMigrating =
    given.length >= 2 && given[0] === "db" && given[1] === "migrate";
  const releaseProfile = given.find(
    (a) => a.startsWith("--release=") && a !== "--release=size",
  );
  if (releaseProfile !== undefined)
    fail(
      `fishc: '${releaseProfile}' isn't a release profile; give '--release' or '--release=size'`,
    );
  const timingsExpanded = expandTimingsArgs(given);
  if (timingsExpanded.error !== undefined) fail(timingsExpanded.error!);
  const argsWithTimings = timingsExpanded.args;
  const { values, positionals } = (() => {
    try {
      return parseArgs({
        args: argsWithTimings.flatMap((a, i) =>
          a === "--lib"
            ? ["--lib=static"]
            : building && a === "--app"
              ? ["--app="]
              : a === "--release=size"
              ? ["--release", "--release-size"]
              : building &&
                  a === "--lto" &&
                  (i + 1 >= (argsWithTimings.length as i64) ||
                    argsWithTimings[(i + 1) as usize]!.startsWith("-") ||
                    argsWithTimings[(i + 1) as usize]!.endsWith(".fsh"))
                ? ["--lto=thin"]
              : formatting && a === "--diff"
                ? ["--diff="]
                : dbMigrating && a === "--status"
                  ? ["--status="]
                  : !linting && a === "--explain"
                    ? ["--explain-errors"]
                    : a === "--sign" &&
                        (i + 1 >= (argsWithTimings.length as i64) ||
                          argsWithTimings[(i + 1) as usize]!.startsWith("-"))
                      ? ["--sign="]
                      : a === "--attest" &&
                          (i + 1 >= (argsWithTimings.length as i64) ||
                            argsWithTimings[(i + 1) as usize]!.startsWith("-"))
                        ? ["--attest="]
                        : benching &&
                            a === "--save" &&
                            (i + 1 >= (argsWithTimings.length as i64) ||
                              argsWithTimings[(i + 1) as usize]!.startsWith(
                                "-",
                              ) ||
                              argsWithTimings[(i + 1) as usize]!.endsWith(
                                ".fsh",
                              ))
                          ? ["--save="]
                          : benching &&
                              a === "--compare" &&
                              (i + 1 >= (argsWithTimings.length as i64) ||
                                argsWithTimings[(i + 1) as usize]!.startsWith(
                                  "-",
                                ) ||
                                argsWithTimings[(i + 1) as usize]!.endsWith(
                                  ".fsh",
                                ))
                            ? ["--compare="]
                            : envCmd && a.startsWith("--check=")
                              ? ["--check", a.slice("--check=".length as i64)]
                              : loading &&
                                  a === "--json" &&
                                  (i + 1 >= (argsWithTimings.length as i64) ||
                                    argsWithTimings[
                                      (i + 1) as usize
                                    ]!.startsWith("-"))
                                ? ["--load-json="]
                                : loading && a === "--json"
                                  ? ["--load-json"]
                                  : loading && a.startsWith("--json=")
                                    ? [
                                        "--load-json=" +
                                          a.slice("--json=".length as i64),
                                      ]
                                    : [a],
        ),
        allowPositionals: true,
        options: {
          out: { type: "string", short: "o" },
          batch: { type: "boolean" },
          socket: { type: "string" },
          "emit-llvm": { type: "boolean" },
          "emit-bc": { type: "boolean" },
          "emit-asm": { type: "boolean" },
          "emit-obj": { type: "boolean" },
          "emit-c": { type: "boolean" },
          "emit-ptx": { type: "boolean" },
          "emit-spirv": { type: "boolean" },
          "emit-unit-manifest": { type: "string" },
          "link-units": { type: "string" },
          "runtime-unit-obj": { type: "boolean" },
          "emit-ast": { type: "boolean" },
          "emit-types": { type: "boolean" },
          "emit-plan": { type: "boolean" },
          emit: { type: "string" },
          image: { type: "string" },
          namespace: { type: "string" },
          replicas: { type: "string" },
          sbom: { type: "boolean" },
          sign: { type: "string" },
          "sign-out": { type: "string" },
          attest: { type: "string" },
          "sign-key": { type: "string" },
          provenance: { type: "string" },
          artifact: { type: "string" },
          "verify-key": { type: "string" },
          release: { type: "boolean" },
          "release-size": { type: "boolean" },
          lto: { type: "string" },
          "target-cpu": { type: "string" },
          opt: { type: "string" },
          "overflow-checks": { type: "boolean" },
          "verify-contracts": { type: "boolean" },
          effects: { type: "boolean" },
          panic: { type: "string", default: "unwind" },
          link: { type: "string", multiple: true },
          prebuilt: { type: "string", multiple: true },
          lib: { type: "string" },
          target: { type: "string" },
          sysroot: { type: "string" },
          static: { type: "boolean" },
          dockerfile: { type: "boolean" },
          expose: { type: "string", multiple: true },
          "ca-certs": { type: "boolean" },
          addon: { type: "boolean" },
          cache: { type: "boolean" },
          npm: { type: "boolean" },
          "npm-name": { type: "string" },
          "npm-version": { type: "string" },
          "npm-platform-pkg": { type: "boolean" },
          python: { type: "boolean" },
          "pg-extension": { type: "boolean" },
          "wasm-ui": { type: "boolean" },
          islands: { type: "boolean" },
          mobile: { type: "string" },
          arena: { type: "string" },
          types: { type: "boolean" },
          json: { type: "boolean" },
          markdown: { type: "boolean" },
          md: { type: "boolean" },
          format: { type: "string" },
          html: { type: "boolean" },
          pretty: { type: "boolean" },
          strict: { type: "boolean" },
          title: { type: "string" },
          version: { type: "string" },
          rank: { type: "boolean" },
          try: { type: "boolean" },
          ts: { type: "boolean" },
          ownership: { type: "boolean" },
          skeleton: { type: "boolean" },
          converge: { type: "boolean" },
          equiv: { type: "boolean" },
          samples: { type: "string" },
          "max-steps": { type: "string" },
          "from-c": { type: "string" },
          tests: { type: "boolean" },
          "node-std": { type: "boolean" },
          "check-rules": { type: "boolean" },
          deps: { type: "boolean" },
          module: { type: "string", multiple: true },
          all: { type: "boolean" },
          files: { type: "boolean" },
          "fail-on-worse": { type: "boolean" },
          self: { type: "string" },
          plan: { type: "string" },
          compare: { type: "string" },
          save: { type: "string" },
          "fail-above": { type: "string" },
          diff: { type: "string" },
          locked: { type: "boolean" },
          offline: { type: "boolean" },
          path: { type: "string" },
          git: { type: "string" },
          rev: { type: "string" },
          rust: { type: "boolean" },
          "dry-run": { type: "boolean" },
          clones: { type: "boolean" },
          dialect: { type: "string" },
          since: { type: "string" },
          "allow-dirty": { type: "boolean" },
          submit: { type: "boolean" },
          fork: { type: "string" },
          registry: { type: "string" },
          token: { type: "string" },
          "no-keychain": { type: "boolean" },
          yes: { type: "boolean" },
          check: { type: "boolean" },
          dir: { type: "string" },
          exclude: { type: "string", multiple: true },
          range: { type: "string" },
          fix: { type: "boolean" },
          leaks: { type: "boolean" },
          "hot-patch": { type: "boolean" },
          copies: { type: "boolean" },
          profile: { type: "boolean" },
          "heap-profile": { type: "boolean" },
          "trace-runtime": { type: "boolean" },
          "fn-reach": { type: "boolean" },
          debug: { type: "boolean", short: "g" },
          attach: { type: "string" },
          core: { type: "string" },
          timings: { type: "boolean" },
          "timings-functions": { type: "boolean" },
          "timings-json": { type: "string" },
          "load-json": { type: "string" },
          "error-format": { type: "string" },
          "all-errors": { type: "boolean" },
          portable: { type: "boolean" },
          "explain-errors": { type: "boolean" },
          "deny-warnings": { type: "boolean" },
          "no-check-cache": { type: "boolean" },
          "no-cache": { type: "boolean" },
          "check-all": { type: "boolean" },
          sandbox: { type: "boolean" },
          "allow-cap": { type: "string", multiple: true },
          "comptime-steps": { type: "string" },
          "comptime-depth": { type: "string" },
          "layout-seed": { type: "string" },
          "move-workers": { type: "string" },
          "check-workers": { type: "string" },
          "runtime-unit": { type: "string", multiple: true },
          "trace-comptime": { type: "boolean" },
          "trace-format": { type: "string" },
          "trace-filter": { type: "string" },
          fallback: { type: "string" },
          shadow: { type: "boolean" },
          sanitize: { type: "string", multiple: true },
          allocator: { type: "string" },
          rule: { type: "string", multiple: true },
          explain: { type: "string" },
          "pgo-instrument": { type: "boolean" },
          pgo: { type: "string", multiple: true },
          "pgo-from": { type: "string" },
          timeout: { type: "string" },
          jobs: { type: "string" },
          shard: { type: "string" },
          repeat: { type: "string" },
          failed: { type: "boolean" },
          "fail-on-skip": { type: "boolean" },
          bail: { type: "boolean" },
          shuffle: { type: "boolean" },
          update: { type: "boolean", short: "u" },
          watch: { type: "boolean" },
          "watch-path": { type: "string", multiple: true },
          clear: { type: "boolean" },
          debounce: { type: "string" },
          verify: { type: "boolean" },
          interpret: { type: "boolean" },
          "check-unsafe": { type: "boolean" },
          fn: { type: "string" },
          line: { type: "string" },
          top: { type: "string" },
          why: { type: "boolean" },
          limit: { type: "string" },
          name: { type: "string" },
          names: { type: "string" },
          symbols: { type: "string" },
          binary: { type: "string" },
          linker: { type: "string" },
          backend: { type: "string" },
          runs: { type: "string" },
          bench: { type: "boolean" },
          good: { type: "string" },
          bad: { type: "string" },
          cmd: { type: "string" },
          "bench-name": { type: "string" },
          threshold: { type: "string" },
          confidence: { type: "string" },
          time: { type: "boolean" },
          "max-time": { type: "string" },
          corpus: { type: "string" },
          artifacts: { type: "string" },
          replay: { type: "string" },
          "no-asan": { type: "boolean" },
          list: { type: "boolean" },
          sim: { type: "boolean" },
          seed: { type: "string" },
          port: { type: "string" },
          seeds: { type: "string" },
          "no-doc": { type: "boolean" },
          coverage: { type: "boolean" },
          mutate: { type: "boolean" },
          "coverage-reporter": { type: "string" },
          min: { type: "string" },
          reporter: { type: "string" },
          "show-output": { type: "boolean" },
          flag: { type: "string", multiple: true },
          package: { type: "string", short: "p" },
          previous: { type: "string" },
          template: { type: "string" },
          learn: { type: "boolean" },
          os: { type: "string" },
          url: { type: "string" },
          app: { type: "string" },
          eval: { type: "string", short: "e" },
          status: { type: "string" },
          reason: { type: "string" },
          force: { type: "boolean" },
          "label-ours": { type: "string" },
          "label-theirs": { type: "string" },
          "marker-size": { type: "string" },
          install: { type: "boolean" },
          "print-config": { type: "boolean" },
          live: { type: "boolean" },
        },
      });
    } catch (e) {
      const message = (e as { message: string }).message;
      const unknown = /^Unknown option '([^']*)'/.exec(message);
      const near =
        unknown === null
          ? undefined
          : flagSuggestion(
              unknown[1]!,
              given.find((a) => !a.startsWith("-")),
            );
      return fail(
        near !== undefined
          ? `fishc: unknown option '${unknown![1]!}'; did you mean '${near}'?`
          : `fishc: ${message}`,
      );
    }
  })();
  // The options given, as Node's parseArgs keys them: those on the command line and `panic`'s default.
  // --registry applies to whatever reads the registry, and -p is taken by throughWorkspace before
  // any command reads its flags, so no command's own flags list them.
  let flags: string[] = [];
  for (const [k, v] of Object.entries(values))
    if (v !== undefined && k !== "registry" && k !== "package") flags.push(k);
  if (values.registry !== undefined) useRegistry(values.registry);
  const links: string[] = values.link === undefined ? [] : [...values.link];
  // The target with `--linker`'s choice, checked before anything is built.
  const linking = (t: Target): Target => {
    const chosen: Target = { ...t, linker: values.linker };
    try {
      linkerFlags(chosen);
    } catch (e) {
      fail((e as { message: string }).message);
    }
    return chosen;
  };
  // Each build compiles within a session of its own, since a check uses up the one it is given.
  const locked = values.locked === true;
  const timed = values.timings === true;
  const timingsFunctions = values["timings-functions"] === true;
  const checking = values["no-check-cache"] === true;
  const json = values["timings-json"];
  const buildFlags = buildFlagsOf(
    values.flag === undefined ? [] : [...values.flag],
  );
  const offline = values.offline === true;
  const steps = values["comptime-steps"];
  const depth = values["comptime-depth"];
  const comptimeSteps =
    steps === undefined
      ? undefined
      : ((wholeNumber(steps) ??
          fail(
            `fishc: --comptime-steps takes a whole number of steps above 0, not '${steps}'`,
          )) as i64);
  const comptimeDepth =
    depth === undefined
      ? undefined
      : ((wholeNumber(depth) ??
          fail(
            `fishc: --comptime-depth takes a whole number of calls above 0, not '${depth}'`,
          )) as i64);
  const rawLayoutSeed = values["layout-seed"];
  const layoutSeed =
    rawLayoutSeed === undefined
      ? undefined
      : (parseSimSeed(rawLayoutSeed) ??
        fail(
          `fishc: --layout-seed takes an unsigned 64-bit integer, not '${rawLayoutSeed}'`,
        ));
  const rawMoveWorkers = values["move-workers"];
  const moveWorkers =
    rawMoveWorkers === undefined
      ? undefined
      : (wholeNumber(rawMoveWorkers) ??
        fail(
          `fishc: --move-workers takes a whole number of workers above 0, not '${rawMoveWorkers}'`,
        ));
  const rawCheckWorkers = values["check-workers"];
  const checkWorkers =
    rawCheckWorkers === undefined
      ? undefined
      : (wholeNumber(rawCheckWorkers) ??
        fail(
          `fishc: --check-workers takes a whole number of workers above 0, not '${rawCheckWorkers}'`,
        ));
  const rawRuntimeUnits: string[] =
    values["runtime-unit"] === undefined ? [] : [...values["runtime-unit"]!];
  const parsedRuntimeUnits = parseRuntimeUnitFlags(rawRuntimeUnits, {
    sourceRoot: sourceRoot(),
  });
  if (parsedRuntimeUnits.ok === false)
    fail(`fishc: ${parsedRuntimeUnits.error}`);
  const runtimeUnitOverrides = parsedRuntimeUnits.overrides;
  const command = positionals.length > 0 ? positionals[0] : undefined;
  const named = positionals.length > 1 ? positionals[1] : undefined;
  if (
    values.panic !== "unwind" &&
    command !== "build" &&
    command !== "run" &&
    command !== "watch" &&
    command !== "debug" &&
    command !== "test" &&
    command !== "dev"
  )
    fail(
      `fishc ${command ?? ""}: '--panic=${values.panic}' applies only to building or running a program`,
    );
  // A build stopped by a signal removes its scratch directories, and a later one those of a build
  // killed outright. The commands that go on after a build handle signals themselves.
  if (command === "build" || command === "run") {
    sweepScratch(false);
    process.on("SIGINT", () => {
      sweepScratch(true);
      process.exit(130);
    });
    process.on("SIGTERM", () => {
      sweepScratch(true);
      process.exit(143);
    });
  }
  // `fishc run <name>`, the name before any `--`, runs the manifest's script of that name, unless
  // `<name>.fsh` is here to run instead.
  const dashes = given.indexOf("--");
  const called =
    command === "run" &&
    named !== undefined &&
    !named.endsWith(".fsh") &&
    !named.endsWith(".ts") &&
    (dashes === -1 || given.indexOf(named!) < dashes)
      ? scriptCalled(named!)
      : undefined;
  // `fishc run`, `fishc watch` and `fishc debug` take the program's arguments after the file, or
  // all of them with no file.
  const file =
    called !== undefined && existsSync(`${named!}.fsh`)
      ? `${named!}.fsh`
      : (command === "run" || command === "watch" || command === "debug") &&
          named !== undefined &&
          !named.endsWith(".fsh") &&
          !named.endsWith(".ts")
        ? undefined
        : named;
  const programArgs = positionals.slice(file === undefined ? 1 : 2);
  // A build of the package around the working directory takes its [profile.dev] or [profile.release].
  const profiled =
    (command === "build" ||
      command === "check" ||
      command === "run" ||
      command === "watch" ||
      command === "dev") &&
    file === undefined &&
    values.lib === undefined
      ? packageProfile(values.release === true)
      : undefined;
  const overflowChecks =
    values["overflow-checks"] === true ? true : profiled?.overflowChecks;
  const verifyContractsFlag = values["verify-contracts"] === true;
  const tracing = values["trace-comptime"] === true;
  const traceFormat = values["trace-format"] ?? "tree";
  const sandboxEnabled = values.sandbox === true;
  let sandboxAllowed: SandboxCapability[] = [];
  const rawAllowCaps: Ref<string[] | undefined> = values["allow-cap"];
  if (rawAllowCaps !== undefined && rawAllowCaps.length > 0 && !sandboxEnabled)
    fail(
      `fishc ${command ?? ""}: '--allow-cap' requires '--sandbox'`,
    );
  if (rawAllowCaps !== undefined) {
    for (const rawCap of rawAllowCaps) {
      const parsedCap = parseSandboxCapability(rawCap);
      if (parsedCap === undefined)
        fail(
          `fishc ${command ?? ""}: unknown sandbox capability '${rawCap}'; valid capabilities are ${SANDBOX_CAPABILITIES.join(", ")}`,
        );
      if (!sandboxAllowed.includes(parsedCap)) sandboxAllowed.push(parsedCap);
    }
  }
  const sessionFor = (): BuildSession => {
    let made = sessionWith(
      locked,
      timed,
      checking,
      json,
      values.backend,
      flagsCopy(buildFlags),
      timingsFunctions,
    );
    made.locking.offline = offline;
    made.comptimeSteps = comptimeSteps;
    made.comptimeDepth = comptimeDepth;
    made.layoutSeed = layoutSeed;
    made.moveWorkers = moveWorkers;
    made.checkWorkers = checkWorkers;
    if (verifyContractsFlag) {
      made.verifyContracts = true;
      made.checkCache = false;
    }
    if (runtimeUnitOverrides.length > 0)
      made.runtimeUnits = copyRuntimeUnitOverrides(runtimeUnitOverrides);
    if (sandboxEnabled) {
      made.sandbox = { enabled: true, allowed: [...sandboxAllowed] };
      made.checkCache = false;
    }
    // A check made under other limits, layout seeds, or runtime units may differ, so none is read or kept.
    if (
      comptimeSteps !== undefined ||
      comptimeDepth !== undefined ||
      layoutSeed !== undefined ||
      runtimeUnitOverrides.length > 0
    )
      made.checkCache = false;
    // A check or a build read from the cache runs no comptime code to trace or bodies to time.
    if (tracing || timingsFunctions) made.checkCache = false;
    if (
      (command === "build" || command === "run" || command === "test") &&
      values["check-all"] !== true &&
      values["emit-types"] !== true
    )
      made.reachableOnly = true;
    // Debug builds check overflow unless a profile says not to; the flag keeps the checks in a release build.
    if (overflowChecks !== undefined)
      made.build = {
        triple: "",
        release: false,
        flags: flagsCopy(buildFlags),
        overflowChecks,
      };
    attachStdImage(made);
    return made;
  };
  if (command === "emit-std-image") {
    if (positionals.length > 2)
      fail(
        `fishc emit-std-image: unexpected argument '${positionals[2]!}'\n${usageOf("emit-std-image")}`,
      );
    for (let i: usize = 1; i < given.length; i++) {
      const arg = given[i]!;
      if (arg === "-o" || arg === "--out") {
        i += 1;
        continue;
      }
      if (arg.startsWith("--out=")) continue;
      if (arg.startsWith("-"))
        fail(
          `fishc emit-std-image: unexpected flag '${arg}'\n${usageOf("emit-std-image")}`,
        );
    }
    if (
      values.out !== undefined &&
      values.out! !== "" &&
      named !== undefined &&
      named! !== ""
    )
      fail(
        `fishc emit-std-image: pass either '-o <path>' or '<path>', not both\n${usageOf("emit-std-image")}`,
      );
    const outPath =
      values.out !== undefined && values.out! !== ""
        ? values.out!
        : named !== undefined && named! !== ""
          ? named!
          : bundledStdImagePath();
    try {
      const emitted = writeStdCheckImage(outPath);
      console.log(
        `wrote ${outPath} (${emitted.byteLength} bytes, ${emitted.image.sections.length} sections, ${emitted.image.instances.length} std instances, digest ${emitted.image.stdDigest.slice(0, 16)})`,
      );
      process.exit(0);
    } catch (e) {
      fail(`fishc emit-std-image: ${e.message}`);
    }
  }
  if (command === "daemon" && positionals.length === 1)
    await serveDaemon(daemonBuild);
  if (
    (command === "worker" && positionals.length === 1) ||
    (command === "build" && values.batch === true && positionals.length === 1)
  ) {
    if (values.socket !== undefined && values.socket! !== "")
      await runWorkerSocket(values.socket!);
    else runWorker();
    process.exit(0);
  }
  if (values.eval !== undefined) {
    if (command !== "run")
      fail(
        `fishc: '-e' gives 'fishc run' a snippet to run; 'fishc ${command ?? ""}' takes no '-e'`,
      );
    if (file !== undefined)
      fail(
        `fishc run -e: runs the snippet it is given, so it takes no file; drop '${file!}' or the '-e'`,
      );
    const others = flags.filter((k) => k !== "eval" && k !== "panic");
    if (others.length > 0)
      fail(
        `fishc run -e: builds the snippet as a script, so it takes no '--${others[0]!}'; write the snippet to a .fsh file and give that to 'fishc run' instead`,
      );
    process.exit(runEval(values.eval!, programArgs));
  }
  if (
    !tracing &&
    (values["trace-format"] !== undefined ||
      values["trace-filter"] !== undefined)
  )
    fail(
      "fishc: '--trace-format' and '--trace-filter' shape what '--trace-comptime' prints; give '--trace-comptime' too",
    );
  if (tracing && command !== "build")
    fail(
      "fishc: '--trace-comptime' traces what 'fishc build' runs while compiling; use it with build",
    );
  if (traceFormat !== "tree" && traceFormat !== "json")
    fail(`fishc build: '--trace-format' is tree or json, not '${traceFormat}'`);
  if (tracing) startTrace(values["trace-filter"] ?? "");
  if (called !== undefined && file === undefined)
    process.exit(ranScript(called!, positionals.slice(2)));
  if (
    json !== undefined &&
    command !== "build" &&
    command !== "check" &&
    command !== "run"
  )
    fail(
      `fishc: '--timings-json' writes the timings of a build, check or run; 'fishc ${command ?? ""}' takes no '--timings-json'`,
    );
  const errorFormat = values["error-format"];
  if (errorFormat !== undefined) {
    if (command !== "build")
      fail(
        `fishc: '--error-format' chooses how a build prints its errors; 'fishc ${command ?? ""}' takes no '--error-format'`,
      );
    if (errorFormat !== "human" && errorFormat !== "github")
      fail(
        `fishc build: '--error-format' takes human or github, not '${errorFormat!}'`,
      );
    GITHUB.store(errorFormat === "github");
  }
  if (values["all-errors"] === true) {
    if (
      command !== "build" &&
      command !== "check" &&
      command !== "run" &&
      command !== "watch"
    )
      fail(
        `fishc: '--all-errors' shows every error a build, check, run or watch found; 'fishc ${command ?? ""}' takes no '--all-errors'`,
      );
    ALL_ERRORS.store(true);
  }
  if (values.portable === true && command !== "check")
    fail(
      `fishc ${command ?? ""}: '--portable' checks that a package runs under Bun as well as natively; run it as 'fishc check --portable'`,
    );
  if (values["explain-errors"] === true) {
    if (command !== "build")
      fail(
        `fishc: '--explain' follows each of a build's errors with its explanation; 'fishc ${command ?? ""}' takes no '--explain', and 'fishc explain <code>' explains one code`,
      );
    EXPLAIN.store(true);
  }
  if (command === "native-object") {
    if (values.out === undefined || positionals.length !== 1)
      fail(
        "usage: fishc native-object [--target <triple>] -o <out.o> < <unit.ll>",
      );
    writeFileSync(
      values.out!,
      nativeObjectForTarget(readFileSync(0), values.target),
    );
    return;
  }
  if (command === "macho-link") {
    if (values.out === undefined || positionals.length < 2)
      fail("usage: fishc macho-link -o <out> <input.o|archive.a>...");
    linkMachOFiles(positionals.slice(1), values.out!, {
      sysroot: values.sysroot,
    });
    return;
  }
  if (values.ts === true && command !== "check")
    fail(
      `fishc ${command ?? ""}: '--ts' checks a plain TypeScript project for type errors alone; run it as 'fishc check --ts [<file.ts|dir>]'`,
    );
  if (
    command === "check" &&
    (values.ts === true ||
      (values.files !== true &&
        values.update !== true &&
        values.package === undefined &&
        isAutoTsCheckTarget(named, process.cwd())))
  ) {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "ts" && k !== "json")
    )
      fail(usageOf("check"));
    process.exit(runTsCheck(named ?? ".", values.json === true));
  }
  throughWorkspace(
    command,
    command === "schema" && positionals.length > 1 && positionals[1] === "proto"
      ? undefined
      : values.package,
    command === "fmt"
      ? positionals.length > 1
      : (command === "build" || command === "check") && file !== undefined,
    values.out !== undefined,
  );
  if (
    command === "check" &&
    (values.files === true || values.update === true)
  ) {
    const allowed = [
      "files",
      "update",
      "panic",
      "locked",
      "offline",
      "no-check-cache",
      "comptime-steps",
      "comptime-depth",
      "flag",
    ];
    if (
      values.files !== true ||
      positionals.length > 2 ||
      flags.some((k) => !allowed.includes(k))
    )
      fail(
        "fishc check --files [<dir>] [--update]: checks each file of a package on its own against its baseline; '--update' writes the baseline, and neither takes a file or a build's flags",
      );
    const found = findManifest(process.cwd());
    const dir =
      named ??
      (found !== undefined
        ? dirname(found!)
        : fail(
            `fishc check --files: no ${MANIFEST} here or in any directory above; give the directory whose files to check`,
          ));
    if (statSync(dir, { throwIfNoEntry: false })?.isDirectory() !== true)
      fail(
        `fishc check --files: '${dir}' isn't a directory; give the directory whose files to check`,
      );
    process.exit(checkedFiles(sessionFor, dir, values.update === true));
  }
  if (command === "repl") {
    if (positionals.length !== 1 || flags.some((k) => k !== "panic"))
      fail(usageOf("repl"));
    runRepl(locked, timed, checking);
  }
  if (command === "jupyter") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("jupyter"));
    try {
      if (named! === "install")
        console.log(`wrote ${install(process.execPath)}`);
      else await runJupyter(named!, locked, timed, checking);
    } catch (e) {
      fail((e as { message: string }).message);
    }
    return;
  }
  // Parses a file without checking it, for test programs that only have to parse.
  if (command === "parse") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("parse"));
    let src = "";
    try {
      src = readFileSync(named!, "utf8");
      parse(src, { last: 0 });
    } catch (err) {
      if (!(err instanceof CompileError))
        fail(
          `fishc parse: can't read '${named!}': ${(err as { message: string }).message}`,
        );
      else console.error(painted(err, named!, src));
      process.exit(1);
    }
    process.exit(0);
  }
  if (command === "upgrade") {
    if (positionals.length > 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("upgrade"));
    try {
      for (const line of upgrade(named)) console.log(line);
    } catch (e) {
      fail(`fishc upgrade: ${e.message}`);
    }
    process.exit(0);
  }
  if (command === "cache") {
    if (
      positionals.length > 2 ||
      (named !== undefined && named !== "clean") ||
      flags.some((k) => k !== "panic")
    )
      fail(usageOf("cache"));
    try {
      if (named === "clean") {
        const was = cleanObjects();
        console.log(`removed ${was.objects} objects, ${sizeText(was.bytes)}`);
      } else {
        const now = cacheUsage();
        console.log(
          `${now.dir}: ${now.objects} objects, ${sizeText(now.bytes)}`,
        );
      }
    } catch (e) {
      fail(`fishc cache: ${e.message}`);
    }
    process.exit(0);
  }
  if (command === "explain") {
    if (positionals.length > 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("explain"));
    if (named === undefined) {
      console.log(explainAll());
      process.exit(0);
    }
    const text = explain(named!);
    if (text === undefined)
      fail(
        `fishc explain: '${named!}' isn't an error code; a code looks like E0201 or W0001, as an error shows it`,
      );
    console.log(text);
    process.exit(0);
  }
  if (command === "doctor") {
    if (
      positionals.length !== 1 ||
      flags.some((k) => k !== "panic" && k !== "sysroot")
    )
      fail(usageOf("doctor"));
    const sysroot = values.sysroot ?? process.env.FISH_SYSROOT;
    process.exit(
      doctor(sysroot !== undefined && sysroot !== "" ? sysroot : undefined),
    );
  }
  if (command === "dts") {
    if (
      positionals.length !== 1 ||
      flags.some((k) => k !== "panic" && k !== "out")
    )
      fail(usageOf("dts"));
    try {
      const text = fishDeclarations();
      if (values.out !== undefined) writeFileSync(values.out!, text);
      else process.stdout.write(text);
    } catch (e) {
      fail(`fishc dts: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "completions") {
    const script = named === undefined ? undefined : completionScript(named!);
    if (
      positionals.length !== 2 ||
      script === undefined ||
      flags.some((k) => k !== "panic")
    )
      fail(usageOf("completions"));
    process.stdout.write(script!);
    process.exit(0);
  }
  if (command === "explain-borrows") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "fn" &&
          k !== "line" &&
          k !== "json" &&
          k !== "html",
      )
    )
      fail(usageOf("explain-borrows"));
    if (values.fn !== undefined && values.line !== undefined)
      fail("fishc explain-borrows: give '--fn' or '--line', not both");
    if (values.json === true && values.html === true)
      fail("fishc explain-borrows: give '--json' or '--html', not both");
    explainFile(
      named!,
      values.fn,
      values.line,
      values.json === true ? "json" : values.html === true ? "html" : "text",
    );
  }
  if (command === "ownership-diff") {
    if (
      positionals.length < 3 ||
      positionals.length > 4 ||
      flags.some((k) => k !== "panic" && k !== "json")
    )
      fail(usageOf("ownership-diff"));
    ownershipDiff(
      positionals[1]!,
      positionals[2]!,
      positionals.length > 3 ? positionals[3] : undefined,
      values.json === true,
    );
  }
  if (command === "review") {
    if (
      positionals.length < 2 ||
      positionals.length > 3 ||
      flags.some(
        (k) => k !== "panic" && k !== "json" && k !== "markdown" && k !== "md",
      )
    )
      fail(usageOf("review"));
    const wantJson = values.json === true;
    const wantMd = values.markdown === true || values.md === true;
    if (wantJson && wantMd)
      fail("fishc review: cannot combine '--json' with '--markdown'");
    try {
      const range = parseReviewRange(positionals[1]!);
      const report = reviewCommits(
        process.cwd(),
        range.base,
        range.head,
        positionals.length > 2 ? positionals[2] : undefined,
      );
      if (wantJson) console.log(formatReviewJson(report));
      else if (wantMd) console.log(formatReviewMarkdown(report));
      else console.log(formatReviewText(report));
      process.exit(0);
    } catch (e) {
      fail(`fishc review: ${e.message}`);
    }
  }
  if (command === "merge-driver") {
    const allowed = new Set([
      "panic",
      "label-ours",
      "label-theirs",
      "marker-size",
      "check",
      "install",
      "print-config",
    ]);
    if (flags.some((k) => !allowed.has(k))) fail(usageOf("merge-driver"));
    if (values["print-config"] === true) {
      if (positionals.length !== 1 || values.install === true)
        fail(usageOf("merge-driver"));
      process.stdout.write(mergeDriverConfigSnippet());
      process.exit(0);
    }
    if (values.install === true) {
      if (positionals.length !== 1) fail(usageOf("merge-driver"));
      const res = installMergeDriver(process.cwd());
      if (!res.ok) fail(res.message);
      console.log(res.message);
      process.exit(0);
    }
    if (positionals.length !== 4) fail(usageOf("merge-driver"));
    const markerRaw = values["marker-size"];
    let markerSize: i64 | undefined = undefined;
    if (markerRaw !== undefined) {
      const parsed = wholeNumber(markerRaw!);
      if (parsed === undefined)
        fail(
          `fishc merge-driver: --marker-size takes a positive integer, not '${markerRaw!}'`,
        );
      markerSize = parsed! as i64;
    }
    const baseFile = positionals[1]!;
    const oursFile = positionals[2]!;
    const theirsFile = positionals[3]!;
    const code = runMergeDriver(baseFile, oursFile, theirsFile, {
      labelOurs: values["label-ours"],
      labelTheirs: values["label-theirs"],
      markerSize,
      checkFile: values.check === true ? oursFile : undefined,
    });
    process.exit(code);
  }
  if (command === "explore") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) => k !== "panic" && k !== "port" && k !== "release" && k !== "out",
      )
    )
      fail(usageOf("explore"));
    const port = values.port ?? "4020";
    if (!/^\d{1,5}$/.test(port) || (parseInt(port) ?? 0) > 65535)
      fail(
        `fishc explore: '--port ${port}' isn't a port; give one from 0 to 65535, 0 for any free one`,
      );
    exploreFile(named!, port, values.out, values.release === true);
  }
  if (command === "proxy") {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "fallback" && k !== "shadow") ||
      values.panic !== "unwind" ||
      values.fallback === undefined
    )
      fail(usageOf("proxy"));
    const fallback = values.fallback!;
    if (!/^https?:\/\/[^\/]/.test(fallback))
      fail(
        `fishc proxy: '--fallback ${fallback}' isn't an http:// or https:// URL`,
      );
    process.exit(
      proxyOf(
        sessionFor(),
        entryOf(positionals.length > 1 ? positionals[1] : undefined, "proxy"),
        fallback,
        values.shadow === true,
      ),
    );
  }
  if (command === "mock") {
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "port" && k !== "seed")
    )
      fail(usageOf("mock"));
    const port = values.port ?? "4010";
    const seed = values.seed ?? "1";
    if (!/^\d{1,5}$/.test(port) || (parseInt(port) ?? 0) > 65535)
      fail(
        `fishc mock: '--port ${port}' isn't a port; give one from 0 to 65535, 0 for any free one`,
      );
    if (!/^\d{1,9}$/.test(seed))
      fail(
        `fishc mock: '--seed ${seed}' isn't a seed; give a whole number below 1000000000`,
      );
    mockFile(named!, port, seed);
  }
  if (command === "load") {
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "load-json")
    )
      fail(usageOf("load"));
    const jsonOut = values["load-json"];
    if (jsonOut !== undefined && jsonOut!.length === 0) fail(usageOf("load"));
    loadFile(named!, jsonOut);
  }
  if (command === "learn") {
    const sub = positionals.length > 1 ? positionals[1] : undefined;
    if (
      positionals.length > 2 ||
      (sub !== undefined && sub !== "hint") ||
      flags.some((k) => k !== "panic" && k !== "check")
    )
      fail(usageOf("learn"));
    const code = await learn(sub === "hint", values.check === true);
    process.exit(code);
  }
  if (command === "routes") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("routes"));
    routesFile(named!);
  }
  if (command === "client") {
    if (positionals.length === 1 && flags.every((k) => k === "panic"))
      clientImports();
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "out" && k !== "types")
    )
      fail(usageOf("client"));
    if (values.types === true) typesFile(named!, values.out);
    openapiFile(named!, values.out, true);
  }
  if (command === "reduce") {
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "out") ||
      values.panic !== "unwind"
    )
      fail(usageOf("reduce"));
    if (!existsSync(named!) || !statSync(named!).isFile())
      fail(`fishc reduce: can't find file '${named!}'`);
    process.exit(reduceProgram(named!, values.out));
  }
  if (command === "doc") {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "out")
    )
      fail(usageOf("doc"));
    process.exit(docSite(file, values.out));
  }
  if (
    command === "openapi" &&
    positionals.length > 1 &&
    positionals[1] === "diff"
  ) {
    if (
      positionals.length !== 4 ||
      flags.some((k) => k !== "panic" && k !== "json")
    )
      fail(usageOf("openapi"));
    openapiDiff(positionals[2]!, positionals[3]!, values.json === true);
  }
  if (
    command === "openapi" &&
    positionals.length > 1 &&
    positionals[1] === "import"
  ) {
    if (
      positionals.length !== 3 ||
      flags.some((k) => k !== "panic" && k !== "out")
    )
      fail(usageOf("openapi"));
    openapiImport(positionals[2]!, values.out);
  }
  if (command === "openapi") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "out" &&
          k !== "pretty" &&
          k !== "title" &&
          k !== "version" &&
          k !== "strict" &&
          k !== "diff",
      )
    )
      fail(usageOf("openapi"));
    openapiFile(
      named!,
      values.out,
      false,
      {
        pretty: values.pretty === true,
        strict: values.strict === true,
        title: values.title,
        version: values.version,
      },
      values.diff,
    );
  }
  if (command === "bloat" && values.diff !== undefined) {
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "diff" && k !== "top")
    )
      fail(usageOf("bloat"));
    reportDiff("bloat", values.diff!, named!, values.top);
  }
  if (command === "allocs" && values.diff !== undefined) {
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "diff" && k !== "top")
    )
      fail(usageOf("allocs"));
    reportDiff("allocs", values.diff!, named!, values.top);
  }
  if (command === "bloat") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "release" &&
          k !== "top" &&
          k !== "json" &&
          k !== "why",
      )
    )
      fail(usageOf("bloat"));
    bloatReport(
      named!,
      values.release === true,
      values.top,
      values.json === true,
      values.why === true,
    );
  }
  if (command === "allocs") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) => k !== "panic" && k !== "release" && k !== "top" && k !== "json",
      )
    )
      fail(usageOf("allocs"));
    allocsReport(
      named!,
      values.release === true,
      values.top,
      values.json === true,
    );
  }
  if (command === "db" && positionals.length < 2) fail(usageOf("db"));
  if (command === "db" && positionals[1] === "check") {
    if (
      positionals.length !== 3 ||
      flags.some((k) => k !== "panic" && k !== "url" && k !== "strict")
    )
      fail(usageOf("db"));
    const code = await dbCheck(
      positionals[2]!,
      values.url ?? process.env.DATABASE_URL,
      values.strict === true,
    );
    process.exit(code);
  }
  if (command === "db" && positionals[1] === "migrate") {
    if (
      positionals.length !== 3 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "dir" &&
          k !== "status" &&
          k !== "dry-run" &&
          k !== "yes",
      )
    )
      fail(usageOf("db"));
    const res = await runDbMigrate({
      url: positionals[2]!,
      dir: values.dir,
      cwd: process.cwd(),
      status: values.status !== undefined,
      dryRun: values["dry-run"] === true,
      yes: values.yes === true,
      interactive: process.stdout.isTTY === true,
      confirm: confirmMigrate,
    });
    if (res.stdout !== "") process.stdout.write(res.stdout);
    if (res.stderr !== "") process.stderr.write(res.stderr);
    process.exit(res.code);
  }
  if (command === "sandbox") {
    if (
      flags.some(
        (k) => k !== "panic" && k !== "out" && k !== "learn" && k !== "os",
      ) ||
      positionals.length < 2 ||
      (values.learn !== true && positionals.length !== 2)
    )
      fail(usageOf("sandbox"));
    sandboxReport(
      positionals.slice(1),
      values.learn === true,
      values.os,
      values.out,
    );
  }
  if (command === "demangle") {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "names")
    )
      fail("usage: fishc demangle [<binary>] [--names <file.fshnames>]");
    demangleReport(named, values.names);
  }
  if (command === "crash") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) =>
          k !== "panic" && k !== "symbols" && k !== "binary" && k !== "json",
      )
    )
      fail(usageOf("crash"));
    crashReport(named!, values.binary, values.symbols, values.json === true);
  }
  if (command === "trace-to-test") {
    if (
      positionals.length !== 2 ||
      flags.some((k) => k !== "panic" && k !== "out" && k !== "app")
    )
      fail(usageOf("trace-to-test"));
    traceToTest(named!, values.app ?? "src/main.fsh:app", values.out);
  }
  if (
    command === "schema" &&
    positionals.length > 1 &&
    positionals[1] === "proto"
  ) {
    if (
      positionals.length !== 3 ||
      flags.some((k) => k !== "panic" && k !== "out" && k !== "previous")
    )
      fail(usageOf("schema"));
    schemaProto(positionals[2]!, values.out, values.package, values.previous);
  }
  if (
    command === "schema" &&
    positionals.length > 1 &&
    positionals[1] === "import"
  ) {
    if (
      positionals.length !== 3 ||
      flags.some((k) => k !== "panic" && k !== "out" && k !== "name")
    )
      fail(usageOf("schema"));
    schemaImport(positionals[2]!, values.out, values.name);
  }
  if (command === "schema") {
    if (
      positionals.length !== 3 ||
      flags.some((k) => k !== "panic" && k !== "pretty" && k !== "out")
    )
      fail(usageOf("schema"));
    schemaFile(named!, positionals[2]!, values.pretty === true, values.out);
  }
  if (command === "eval") {
    if (
      positionals.length !== 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "format" &&
          k !== "out" &&
          k !== "comptime-steps" &&
          k !== "comptime-depth",
      )
    )
      fail(usageOf("eval"));
    evalFile(named!, values.format ?? "json", values.out, sessionFor());
  }
  if (command === "deploy") {
    if (
      positionals.length > 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "emit" &&
          k !== "out" &&
          k !== "name" &&
          k !== "image" &&
          k !== "namespace" &&
          k !== "replicas",
      )
    )
      fail(usageOf("deploy"));
    deployFile(
      named,
      values.emit,
      values.out,
      values.name,
      values.image,
      values.namespace,
      values.replicas,
    );
  }
  if (command === "env") {
    if (
      positionals.length < 2 ||
      positionals.length > (values.check === true ? 3 : 2) ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "format" &&
          k !== "json" &&
          k !== "out" &&
          k !== "check",
      )
    )
      fail(usageOf("env"));
    envFile(
      named!,
      values.format,
      values.json === true,
      values.out,
      values.check === true,
      positionals.length === 3 ? positionals[2] : undefined,
      sessionFor(),
    );
  }
  if (command === "expand") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("expand"));
    expandReport(named!);
  }
  if (command === "codemod") {
    if (
      positionals.length < 3 ||
      flags.some((k) => k !== "panic" && k !== "dry-run")
    )
      fail(usageOf("codemod"));
    codemodReport(
      positionals[1]!,
      positionals.slice(2),
      values["dry-run"] === true,
    );
  }
  if (command === "type") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("type"));
    typeReport(named!);
  }
  if (command === "layout") {
    if (
      positionals.length !== 3 ||
      flags.some((k) => k !== "panic" && k !== "json" && k !== "layout-seed")
    )
      fail("usage: fishc layout <file.fsh> <type> [--json]");
    layoutTypes(named!, positionals[2]!, values.json === true, layoutSeed);
  }
  if (command === "heap") {
    if (
      positionals.length !== 4 ||
      positionals[1] !== "diff" ||
      flags.some((k) => k !== "panic")
    )
      fail(usageOf("heap"));
    try {
      for (const line of heapDiffFiles(positionals[2]!, positionals[3]!))
        console.log(line);
    } catch (e) {
      fail(`fishc heap diff: ${e.message}`);
    }
    process.exit(0);
  }
  if (command === "db") {
    if (
      positionals.length === 4 &&
      positionals[1] === "diff" &&
      !flags.some((k) => k !== "panic" && k !== "out" && k !== "dialect")
    )
      dbDiff(positionals[2]!, positionals[3]!, values.dialect, values.out);
    if (
      positionals.length !== 3 ||
      positionals[1] !== "pull" ||
      flags.some((k) => k !== "panic" && k !== "out")
    )
      fail(usageOf("db"));
    dbPull(positionals[2]!, values.out);
  }
  if (command === "durable") {
    if (positionals.length < 2) fail(usageOf("durable"));
    const sub = positionals[1]!;
    if (sub === "list") {
      if (
        positionals.length !== 3 ||
        flags.some((k) => k !== "panic" && k !== "status" && k !== "json")
      )
        fail(usageOf("durable"));
      try {
        const res = await listWorkflows(positionals[2]!, values.status);
        console.log(
          values.json === true
            ? formatListJson(res)
            : formatListText(res, values.status),
        );
      } catch (e) {
        fail(`fishc durable list: ${e.message}`);
      }
      process.exit(0);
    }
    if (sub === "show") {
      if (
        positionals.length !== 4 ||
        flags.some((k) => k !== "panic" && k !== "json")
      )
        fail(usageOf("durable"));
      try {
        const res = await showWorkflow(positionals[2]!, positionals[3]!);
        console.log(
          values.json === true ? formatShowJson(res) : formatShowText(res),
        );
      } catch (e) {
        fail(`fishc durable show: ${e.message}`);
      }
      process.exit(0);
    }
    if (sub === "retry") {
      if (
        positionals.length !== 4 ||
        flags.some((k) => k !== "panic" && k !== "force" && k !== "json")
      )
        fail(usageOf("durable"));
      try {
        const res = await retryWorkflow(
          positionals[2]!,
          positionals[3]!,
          values.force === true,
        );
        console.log(
          values.json === true ? formatRetryJson(res) : formatRetryText(res),
        );
      } catch (e) {
        fail(`fishc durable retry: ${e.message}`);
      }
      process.exit(0);
    }
    if (sub === "cancel") {
      if (
        positionals.length !== 4 ||
        flags.some((k) => k !== "panic" && k !== "reason" && k !== "json")
      )
        fail(usageOf("durable"));
      try {
        const res = await cancelWorkflow(
          positionals[2]!,
          positionals[3]!,
          values.reason,
        );
        console.log(
          values.json === true ? formatCancelJson(res) : formatCancelText(res),
        );
      } catch (e) {
        fail(`fishc durable cancel: ${e.message}`);
      }
      process.exit(0);
    }
    fail(usageOf("durable"));
  }
  if (command === "i18n") {
    if (positionals.length < 2 || positionals.length > 3) fail(usageOf("i18n"));
    const sub = positionals[1]!;
    if (
      sub !== "extract" ||
      flags.some((k) => k !== "panic" && k !== "dry-run" && k !== "json")
    )
      fail(usageOf("i18n"));
    const target = positionals.length === 3 ? positionals[2] : undefined;
    try {
      const res = extractI18nCatalogs(target, values["dry-run"] === true);
      console.log(
        values.json === true ? formatExtractJson(res) : formatExtractText(res),
      );
    } catch (e) {
      fail(`fishc i18n extract: ${e.message}`);
    }
    process.exit(0);
  }
  if (command === "site") {
    const sub = positionals.length > 1 ? positionals[1] : "";
    if (
      (sub !== "build" && sub !== "serve") ||
      positionals.length > 3 ||
      flags.some(
        (k) =>
          k !== "panic" && k !== "out" && (sub !== "serve" || k !== "port"),
      )
    )
      fail(usageOf("site"));
    const root = positionals.length > 2 ? positionals[2]! : ".";
    const problem = notSite(root);
    if (problem !== undefined) fail(`fishc site: ${problem!}`);
    const siteOut = values.out ?? join(root, "dist");
    if (sub === "build")
      process.exit(
        buildSiteOnce(root, siteOut, "build", siteBinary) === undefined ? 1 : 0,
      );
    const port = values.port ?? "3000";
    if (!/^\d{1,5}$/.test(port) || (parseInt(port) ?? 0) > 65535)
      fail(
        `fishc site: '--port ${port}' isn't a port; give one from 0 to 65535, 0 for any free one`,
      );
    await watchSite(root, siteOut, port, siteBinary);
  }
  if (command === "wit") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf("wit"));
    witFile(named!);
  }
  if (command === "bind") {
    if (
      positionals.length < 3 ||
      (positionals[1] !== "c" && positionals[1] !== "rust") ||
      flags.some((k) => k !== "panic" && k !== "out")
    )
      fail(usageOf("bind"));
    if (positionals[1] === "rust") {
      if (positionals.length !== 3) fail(usageOf("bind"));
      bindRust(positionals[2]!, values.out);
    }
    bindFile(positionals[2]!, values.out, positionals.slice(3));
  }
  if (command === "compare") {
    if (
      positionals.length < 3 ||
      !positionals[2]!.endsWith(".fsh") ||
      flags.some(
        (k) =>
          k !== "time" &&
          k !== "runs" &&
          k !== "release" &&
          k !== "json" &&
          k !== "panic",
      )
    )
      fail(usageOf("compare"));
    if (values.runs !== undefined && values.time !== true)
      fail("fishc compare: '--runs' only applies with '--time'");
    const runs: usize =
      values.runs === undefined
        ? 5
        : (wholeNumber(values.runs) ??
          fail(
            `fishc compare: --runs takes a whole number above 0, not '${values.runs}'`,
          ));
    process.exit(
      compareRuns(positionals[1]!, positionals[2]!, positionals.slice(3), {
        time: values.time === true,
        runs,
        release: values.release === true || values.time === true,
        json: values.json === true,
      }),
    );
  }
  if (command === "unused") {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "json" && k !== "panic")
    )
      fail(usageOf("unused"));
    process.exit(
      unusedIn(
        positionals.length > 1 ? positionals[1]! : ".",
        values.json === true,
      ),
    );
  }
  if (command === "survey" && values.deps === true) {
    if (
      positionals.length > 2 ||
      flags.some(
        (k) => k !== "deps" && k !== "all" && k !== "json" && k !== "panic",
      )
    )
      fail(usageOf("survey"));
    const apis = dependencyApis(positionals.length > 1 ? positionals[1]! : ".");
    if (typeof apis === "string") fail(`fishc survey: ${apis}`);
    else
      console.log(
        values.json === true
          ? indented(JSON.stringify(apis))
          : formatDependencyApis(apis, values.all === true),
      );
    process.exit(0);
  }
  if (command === "survey" && values["check-rules"] === true) {
    if (
      positionals.length > 1 ||
      values.plan === undefined ||
      flags.some(
        (k) =>
          k !== "check-rules" && k !== "plan" && k !== "json" && k !== "panic",
      )
    )
      fail(usageOf("survey"));
    let plan: Plan | undefined = undefined;
    try {
      plan = readPlan(values.plan!);
    } catch (e) {
      fail(
        `fishc survey: the plan '${values.plan!}' can't be read: ${(e as { message: string }).message}`,
      );
    }
    const checked = checkRules(ruleFeatures(), plan!);
    console.log(
      values.json === true
        ? indented(JSON.stringify(checked))
        : formatRuleCheck(checked),
    );
    process.exit(checked.missing.length + checked.done.length > 0 ? 1 : 0);
  }
  if (command === "survey" && values["node-std"] === true) {
    if (
      positionals.length > 2 ||
      flags.some(
        (k) =>
          k !== "node-std" &&
          k !== "module" &&
          k !== "all" &&
          k !== "json" &&
          k !== "panic",
      )
    )
      fail(usageOf("survey"));
    const only: string[] =
      values.module === undefined ? [] : [...values.module];
    const coverage = nodeCoverage(
      positionals.length > 1 ? positionals[1]! : ".",
      only,
    );
    if (typeof coverage === "string") fail(`fishc survey: ${coverage}`);
    else
      console.log(
        values.json === true
          ? indented(JSON.stringify(coverage))
          : formatNodeCoverage(coverage, values.all === true),
      );
    process.exit(0);
  }
  if (command === "survey") {
    let dirs = positionals.slice(1);
    const usage = usageOf("survey");
    const surveyAllowed = new Set([
      "panic",
      "rank",
      "self",
      "plan",
      "compare",
      "fail-on-worse",
      "files",
      "profile",
      "json",
      "format",
      "html",
      "out",
      "exclude",
      "try",
      "ownership",
    ]);
    if (flags.some((k) => !surveyAllowed.has(k))) fail(usage);
    // `--profile` is build's boolean flag, so the profile is the argument naming a file; the
    // project, a directory, defaults to the current one.
    let profile: string | undefined = undefined;
    if (values.profile === true) {
      const given = dirs.filter(
        (d) => existsSync(d) && !statSync(d).isDirectory(),
      );
      if (given.length !== 1)
        fail(
          "fishc survey: --profile reads one CPU profile; give its file, as in 'fishc survey <dir> --profile cpu.cpuprofile'",
        );
      profile = given[0]!;
      dirs = dirs.filter((d) => d !== profile);
      if (dirs.length === 0) dirs = ["."];
      if (
        values.rank === true ||
        values.compare !== undefined ||
        values.files === true
      )
        fail(
          "fishc survey: --profile ranks one project's files by a profile; leave out --rank, --compare and --files",
        );
    }
    const extra = values.self !== undefined || values.plan !== undefined;
    if (
      dirs.length === 0 ||
      (values.rank !== true && (dirs.length > 1 || extra)) ||
      values.module !== undefined ||
      values.all === true
    )
      fail(usage);
    if (values.rank === true && values.compare !== undefined)
      fail(
        "fishc survey: --compare compares one project's survey; rankings can't be compared yet",
      );
    const format = values.format ?? (values.json === true ? "json" : "text");
    if (format !== "text" && format !== "md" && format !== "json")
      fail(`fishc survey: '${format}' isn't a format; give text, md or json`);
    if (values.json === true && format !== "json")
      fail(
        "fishc survey: --json and --format md ask for different formats; give one",
      );
    if (values.rank === true && format === "md")
      fail("fishc survey: rankings print as text or json, not md");
    if (
      values.files === true &&
      (values.rank === true || values.compare !== undefined)
    )
      fail(
        "fishc survey: --files lists one project's files by readiness; leave out --rank and --compare",
      );
    if (values["fail-on-worse"] === true && values.compare === undefined)
      fail(
        "fishc survey: --fail-on-worse gates on a comparison; give the baseline with --compare <old.json>",
      );
    if (values.files === true && format === "md")
      fail("fishc survey: --files prints as text or json, not md");
    if (profile !== undefined && format === "md")
      fail("fishc survey: --profile prints as text or json, not md");
    const exclude: string[] =
      values.exclude === undefined ? [] : [...values.exclude];
    for (const g of exclude)
      if (g === "" || g.startsWith("/") || g.split("/").includes(".."))
        fail(
          `fishc survey: '--exclude ${g}' reaches outside the project; a glob is relative to the directory surveyed, with no '..'`,
        );
    if (
      values["try"] === true &&
      (values.compare !== undefined || values.files === true || format === "md")
    )
      fail(
        "fishc survey: --try prints as text or json, alone or with --rank; leave out --compare, --files and --format md",
      );
    if (
      values.ownership === true &&
      (values.rank === true ||
        values["try"] === true ||
        values.compare !== undefined ||
        values.files === true ||
        format === "md")
    )
      fail(
        "fishc survey: --ownership sketches one project alone, as text or json; leave out --rank, --try, --compare, --files and --format md",
      );
    if (values.out !== undefined && values.html !== true)
      fail("fishc survey: -o writes an HTML report; pass --html");
    if (
      values.html === true &&
      (values.json === true || values.format !== undefined)
    )
      fail(
        "fishc survey: --html writes a one-page HTML report; leave out --json and --format",
      );
    if (
      values.html === true &&
      (values.rank === true ||
        values.compare !== undefined ||
        values.files === true ||
        profile !== undefined ||
        values["try"] === true ||
        values.ownership === true)
    )
      fail(
        "fishc survey: --html writes a one-page report for one project; leave out --rank, --compare, --files, --profile, --try and --ownership",
      );
    // `--compare old.json new.json` compares two saved reports, surveying nothing.
    const saved =
      values.compare !== undefined &&
      dirs.length === 1 &&
      existsSync(dirs[0]!) &&
      statSync(dirs[0]!).isFile();
    if (!saved)
      for (const dir of dirs) checkProject(dir, false, exclude.clone());
    if (values.self !== undefined) checkProject(values.self, true);
    // A directory given twice, or inside another given, would count its files twice.
    const real = dirs.map((d) => realpathSync(d));
    const nested = real.findIndex((d, k) =>
      real.some((e, l) => l !== k && (d === e ? l < k : d.startsWith(e + sep))),
    );
    if (nested >= 0)
      fail(
        `fishc survey: '${dirs[nested as usize]}' is already surveyed as part of another directory given`,
      );
    if (values.rank === true) {
      let plan: Plan | undefined = undefined;
      try {
        plan = values.plan !== undefined ? readPlan(values.plan) : undefined;
      } catch (e) {
        fail(
          `fishc survey: the plan '${values.plan ?? ""}' can't be read: ${(e as { message: string }).message}`,
        );
      }
      const planned = plan !== undefined;
      const ranking = rank(
        dirs,
        values.self,
        plan,
        exclude,
        values["try"] === true,
      );
      console.log(
        format === "json"
          ? indented(JSON.stringify(ranking))
          : formatRanking(ranking, planned),
      );
    } else if (profile !== undefined) {
      let text = "";
      try {
        // A profile of a long run is tens of megabytes; far larger isn't one worth reading.
        if (statSync(profile).size > 1024 * 1024 * 1024)
          throw new Error("it is too large to read");
        text = readFileSync(profile, "utf8");
      } catch (e) {
        fail(
          `fishc survey: the profile '${profile}' can't be read: ${(e as { message: string }).message}`,
        );
      }
      try {
        const ranking = profileRanking(dirs[0]!, text);
        console.log(
          format === "json"
            ? indented(JSON.stringify(ranking))
            : formatProfile(ranking),
        );
      } catch (e) {
        fail(
          `fishc survey: the profile '${profile}' can't be ranked: ${(e as { message: string }).message}`,
        );
      }
    } else if (values.ownership === true) {
      const o = sketch(file!);
      console.log(
        format === "json" ? indented(JSON.stringify(o)) : formatSketch(o),
      );
    } else if (values["try"] === true) {
      const t = trial(file!);
      console.log(
        format === "json" ? indented(JSON.stringify(t)) : formatTrial(t),
      );
    } else if (values.html === true) {
      const html = surveyHtml(file!, exclude);
      if (values.out !== undefined) {
        try {
          writeFileSync(values.out!, html);
        } catch (e) {
          fail(
            `fishc survey: can't write '${values.out!}': ${(e as { message: string }).message}`,
          );
        }
      } else {
        process.stdout.write(html);
      }
    } else if (values.files === true) {
      const files = readiness(file!, exclude);
      console.log(
        format === "json"
          ? indented(JSON.stringify({ files }))
          : formatReadiness(files),
      );
    } else if (values.compare !== undefined) {
      const then = savedSurvey(values.compare, "baseline");
      const c = compare(
        then,
        saved ? savedSurvey(file!, "report") : survey(file!, exclude),
      );
      console.log(
        format === "json"
          ? indented(JSON.stringify(c))
          : format === "md"
            ? formatComparisonMarkdown(c)
            : formatComparison(c),
      );
      if (values["fail-on-worse"] === true) {
        const why = worse(c);
        for (const w of why)
          console.error(`fishc survey: worse than the baseline: ${w}`);
        if (why.length > 0) process.exit(1);
      }
    } else {
      const report = survey(file!, exclude, true);
      console.log(
        format === "json"
          ? indented(JSON.stringify(report))
          : format === "md"
            ? formatReportMarkdown(report)
            : formatReport(report),
      );
    }
    process.exit(0);
  }
  if (command === "port" && values["from-c"] !== undefined) {
    if (
      flags.some(
        (k) =>
          k !== "from-c" && k !== "out" && k !== "compare" && k !== "panic",
      )
    )
      fail(usageOf("port"));
    portFromC(
      values["from-c"]!,
      values.out,
      values.compare,
      positionals.slice(1),
    );
  }
  if (command === "port") {
    const convergeMode = values.converge === true;
    const equivMode = values.equiv === true;
    const maxStepsArg = values["max-steps"];
    const samplesArg = values.samples;
    const seedArg = values.seed;
    if (
      positionals.length !== 2 ||
      (values.skeleton !== true &&
        values.tests !== true &&
        !convergeMode &&
        !equivMode) ||
      (maxStepsArg !== undefined && !convergeMode) ||
      ((samplesArg !== undefined || seedArg !== undefined) && !equivMode) ||
      flags.some(
        (k) =>
          k !== "skeleton" &&
          k !== "tests" &&
          k !== "converge" &&
          k !== "equiv" &&
          k !== "max-steps" &&
          k !== "samples" &&
          k !== "seed" &&
          k !== "out" &&
          k !== "panic",
      )
    )
      fail(usageOf("port"));
    let maxSteps: usize = DEFAULT_CONVERGE_STEPS;
    if (maxStepsArg !== undefined) {
      const raw = maxStepsArg!;
      if (!/^[0-9]+$/.test(raw))
        fail(
          `fishc port: --max-steps expects a non-negative integer, got '${raw}'`,
        );
      const parsed = parseInt(raw, 10);
      if (parsed === null || parsed! < 0)
        fail(
          `fishc port: --max-steps expects a non-negative integer, got '${raw}'`,
        );
      maxSteps = parsed! as usize;
    }
    let samples: usize = DEFAULT_EQUIV_SAMPLES;
    if (samplesArg !== undefined) {
      const raw = samplesArg!;
      if (!/^[0-9]+$/.test(raw))
        fail(`fishc port: --samples expects a positive integer, got '${raw}'`);
      const parsed = parseInt(raw, 10);
      if (parsed === null || parsed! <= 0)
        fail(`fishc port: --samples expects a positive integer, got '${raw}'`);
      samples = parsed! as usize;
    }
    let seed: u64 = DEFAULT_EQUIV_SEED;
    if (seedArg !== undefined) {
      const raw = seedArg!;
      if (!/^[0-9]+$/.test(raw))
        fail(`fishc port: --seed expects a non-negative integer, got '${raw}'`);
      const parsed = parseInt(raw, 10);
      if (parsed === null || parsed! < 0)
        fail(`fishc port: --seed expects a non-negative integer, got '${raw}'`);
      seed = parsed! as u64;
    }
    const dir = positionals[1]!;
    checkProject(dir, false, [], "port");
    let exitCode: i64 = 0;
    try {
      if (convergeMode) {
        if (values.tests !== true || values.skeleton === true)
          console.log(
            formatConverge(convergePort(dir, values.out, false, maxSteps)),
          );
        if (values.tests === true)
          console.log(
            formatConverge(convergePort(dir, values.out, true, maxSteps)),
          );
      } else {
        if (values.skeleton === true)
          console.log(formatPort(skeleton(dir, values.out)));
        if (values.tests === true)
          console.log(formatPort(portTests(dir, values.out)));
      }
      if (equivMode) {
        const eq = equivPort(dir, values.out, process.execPath, {
          samples,
          seed,
        });
        console.log(formatEquiv(eq));
        if (!equivPassed(eq)) exitCode = 1;
      }
    } catch (e) {
      fail(`fishc port: ${(e as { message: string }).message}`);
    }
    process.exit(exitCode);
  }
  if (command === "fmt") {
    const usage = usageOf("fmt");
    let paths = positionals.slice(1);
    if (
      flags.some(
        (k) =>
          k !== "check" &&
          k !== "panic" &&
          k !== "exclude" &&
          k !== "diff" &&
          k !== "range",
      ) ||
      (paths.includes("-") && paths.length > 1) ||
      (values.diff !== undefined && values.diff !== "")
    )
      fail(usage);
    const check = values.check === true;
    const diff = values.diff === "";
    const lines =
      values.range === undefined ? undefined : rangeOf(values.range!, paths);
    const found = findManifest(process.cwd());
    let width: i64 = 80;
    let listed: string[] = [];
    let sort = false;
    if (found !== undefined) {
      try {
        const manifest = loadManifest(found!);
        if (manifest.fmtWidth !== undefined) width = manifest.fmtWidth!;
        if (manifest.fmtExclude !== undefined) listed = manifest.fmtExclude!;
        sort = manifest.fmtSortImports === true;
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        console.error(painted(e, relative(process.cwd(), found!), ""));
        process.exit(1);
      }
    }
    if (paths.length > 0 && paths[0] === "-")
      process.exit(formatStdin(check, width, diff, sort, lines));
    if (paths.length === 0) {
      if (found === undefined)
        fail(
          `fishc fmt: no ${MANIFEST} here or in any directory above; name the files to format, or run it inside a package`,
        );
      paths.push(dirname(found!));
    }
    const given: string[] =
      values.exclude === undefined ? [] : [...values.exclude];
    let skip: Excluded = {
      dir: found === undefined ? process.cwd() : dirname(found!),
      globs: given,
    };
    for (const g of skip.globs)
      if (g === "" || g.startsWith("/") || g.split("/").includes(".."))
        fail(
          `fishc fmt: '--exclude ${g}' reaches outside the package; a glob is relative to the directory holding ${MANIFEST}, with no '..'`,
        );
    for (const g of listed) skip.globs.push(g);
    process.exit(formatPaths(paths, check, skip, width, diff, sort, lines));
  }
  if (command === "lint") {
    let paths = positionals.slice(1);
    if (values.panic !== "unwind") fail(usageOf("lint"));
    if (values.ownership === true) {
      if (
        flags.some(
          (k) => k !== "panic" && k !== "ownership" && k !== "json",
        )
      )
        fail(usageOf("lint"));
      if (paths.length === 0) paths.push(".");
      process.exit(lintOwnership(paths, values.json === true));
    }
    if (values.list === true || values.explain !== undefined) {
      if (
        paths.length > 0 ||
        flags.some((k) => k !== "panic" && k !== "list" && k !== "explain") ||
        (values.list === true && values.explain !== undefined)
      )
        fail(usageOf("lint"));
      if (values.list === true) console.log(ruleList());
      else
        console.log(
          explainRule(values.explain!) ??
            fail(
              `fishc lint: '${values.explain!}' isn't a rule; the rules are ${RULES.join(", ")}`,
            ),
        );
      process.exit(0);
    }
    if (
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "fix" &&
          k !== "rule" &&
          k !== "json" &&
          k !== "diff",
      )
    )
      fail(usageOf("lint"));
    const diff = values.diff !== undefined;
    if (
      diff &&
      (values.diff !== "" || values.fix !== true || values.json === true)
    )
      fail(usageOf("lint"));
    const rules = values.rule === undefined ? undefined : [...values.rule];
    const unknown =
      rules === undefined ? undefined : rules.find((r) => !RULES.includes(r));
    if (unknown !== undefined)
      fail(
        `fishc lint: '${unknown}' isn't a rule; the rules are ${RULES.join(", ")}`,
      );
    if (paths.length === 0) {
      const found =
        findManifest(process.cwd()) ??
        fail(
          `fishc lint: no ${MANIFEST} here or in any directory above; name the files to lint, or run it inside a package`,
        );
      paths.push(dirname(found!));
    }
    process.exit(
      lintPaths(paths, values.fix === true, rules, values.json === true, diff),
    );
  }
  if (command === "fix") {
    const usage = usageOf("fix");
    const allowed = new Set(["panic", "dry-run", "check", "clones"]);
    if (
      positionals.length > 2 ||
      flags.some((k) => !allowed.has(k)) ||
      values.panic !== "unwind"
    )
      fail(usage);
    const dryRun = values["dry-run"] === true;
    const checkOnly = values.check === true;
    const clones = values.clones === true;
    let entry = file;
    let manifest: string | undefined = undefined;
    let projectRoot = "";
    if (entry !== undefined) {
      if (!existsSync(entry!) || !statSync(entry!).isFile())
        fail(`fishc fix: can't find file '${entry!}'`);
      const found = findManifest(dirname(resolve(entry!)));
      manifest = found;
      projectRoot =
        found !== undefined ? dirname(found!) : dirname(resolve(entry!));
    } else {
      const found =
        findManifest(process.cwd()) ??
        fail(
          `fishc fix: no ${MANIFEST} here or in any directory above; give a .fsh file or run inside a package`,
        );
      try {
        const pkg = loadManifest(found!, "entry");
        manifest = found;
        projectRoot = pkg.dir;
        entry = join(pkg.dir, pkg.entry);
      } catch (e) {
        if (e instanceof CompileError) {
          console.error(
            painted(
              e,
              relative(process.cwd(), found!),
              readFileSync(found!, "utf8"),
            ),
          );
          process.exit(1);
        }
        fail(`fishc fix: ${(e as { message: string }).message}`);
      }
    }
    try {
      const report = clones
        ? fixClones(entry!, manifest, projectRoot)
        : fixProgram(entry!, manifest, projectRoot);
      const cwd = process.cwd();
      let writeFailed = false;
      let failedPaths = new Set<string>();
      if (!dryRun && !checkOnly) {
        for (const [path, text] of report.edited) {
          const orig = report.originals.get(path) ?? "";
          const failed = rewrite(path, text, Buffer.from(orig));
          if (failed !== undefined) {
            console.error(
              `fishc fix: can't write '${displayFixPath(path, cwd)}': ${failed}`,
            );
            writeFailed = true;
            failedPaths.add(path);
          }
        }
      }
      let reportedCount: usize = 0;
      for (const a of report.applied) {
        if (failedPaths.has(a.file)) continue;
        const verb = dryRun || checkOnly ? "would fix" : "fixed";
        console.log(
          `${verb} [${a.kind}] ${displayFixPath(a.file, cwd)}:${a.line}: ${a.message}`,
        );
        reportedCount++;
      }
      for (const s of report.skipped) {
        console.log(
          `skipped [${s.kind}] ${displayFixPath(s.file, cwd)}:${s.line}: ${s.message}`,
        );
      }
      const entryText =
        report.edited.get(realpathSync(resolve(entry!))) ??
        report.originals.get(realpathSync(resolve(entry!))) ??
        "";
      for (const rem of report.remaining) {
        console.error(
          painted(
            rem,
            displayFixPath(realpathSync(resolve(entry!)), cwd),
            entryText,
            "error",
            false,
          ),
        );
      }
      const count = dryRun || checkOnly ? report.applied.length : reportedCount;
      const fileCount =
        dryRun || checkOnly
          ? report.edited.size
          : report.edited.size - failedPaths.size;
      if (count === 0 && report.remaining.length === 0 && !writeFailed) {
        console.log("nothing to fix");
      } else {
        const prefix = dryRun || checkOnly ? "would apply" : "applied";
        const suffix =
          report.remaining.length > 0
            ? `, ${report.remaining.length} error${report.remaining.length === 1 ? "" : "s"} remaining`
            : "";
        console.log(
          `${prefix} ${count} fix${count === 1 ? "" : "es"} in ${fileCount} file${fileCount === 1 ? "" : "s"}${suffix}`,
        );
      }
      if (
        writeFailed ||
        report.remaining.length > 0 ||
        (checkOnly && count > 0)
      )
        process.exit(1);
      process.exit(0);
    } catch (e) {
      console.error(`fishc fix: ${(e as { message: string }).message}`);
      process.exit(1);
    }
  }
  if (command === "test") {
    // Tests are built to unwind, so `--panic=abort` is refused rather than ignored.
    const usage = usageOf("test");
    // Checking unsafe code is interpreting the tests with raw pointers followed, so it is refused
    // beside whatever --interpret is.
    const interpreting =
      values.interpret === true || values["check-unsafe"] === true;
    if (values.interpret === true && values["check-unsafe"] === true)
      fail(usage);
    if (
      positionals.length > 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "release" &&
          k !== "timeout" &&
          k !== "jobs" &&
          k !== "sim" &&
          k !== "seed" &&
          k !== "seeds" &&
          k !== "no-doc" &&
          k !== "no-cache" &&
          k !== "flag" &&
          k !== "watch" &&
          k !== "live" &&
          k !== "interpret" &&
          k !== "check-unsafe" &&
          k !== "coverage" &&
          k !== "coverage-reporter" &&
          k !== "min" &&
          k !== "since" &&
          k !== "mutate" &&
          k !== "reporter" &&
          k !== "debug" &&
          k !== "out" &&
          k !== "show-output" &&
          k !== "offline" &&
          k !== "shard" &&
          k !== "repeat" &&
          k !== "failed" &&
          k !== "fail-on-skip" &&
          k !== "bail" &&
          k !== "shuffle" &&
          k !== "update" &&
          k !== "comptime-steps" &&
          k !== "comptime-depth" &&
          k !== "layout-seed" &&
          k !== "runtime-unit" &&
          k !== "target" &&
          k !== "sysroot" &&
          k !== "check-all" &&
          k !== "list" &&
          k !== "link-units",
      ) ||
      values.panic !== "unwind" ||
      ((values.watch === true || values.live === true) &&
        (interpreting || values.shard !== undefined))
    )
      fail(usage);
    if (values.list === true) {
      if (
        flags.some(
          (k) =>
            k !== "panic" && k !== "list" && k !== "shard" && k !== "no-doc",
        )
      )
        fail(
          "fishc test: --list names the tests from their files without building them; it takes a file or a filter, --shard and --no-doc",
        );
      const shard =
        values.shard === undefined
          ? undefined
          : (parseShard(values.shard) ??
            fail(
              `fishc test: --shard takes <index>/<count>, the index from 1 to the count, as in '--shard 2/4', not '${values.shard}'`,
            ));
      const found =
        findManifest(process.cwd()) ??
        fail(
          `fishc test: no ${MANIFEST} here or in any directory above; tests run inside a package`,
        );
      process.exit(
        listTests(dirname(found!), file, shard, values["no-doc"] !== true),
      );
    }
    // A debug build is made for a debugger to run, so it takes only where it goes and the release flag.
    const debugging = values.debug === true || values.out !== undefined;
    if (
      debugging &&
      (values.debug !== true ||
        values.out === undefined ||
        flags.some(
          (k) =>
            k !== "panic" &&
            k !== "release" &&
            k !== "debug" &&
            k !== "out" &&
            k !== "flag" &&
            k !== "offline",
        ))
    )
      fail(usage);
    let options = runDefaults();
    const reporter = values["coverage-reporter"];
    if (reporter !== undefined && values.coverage !== true)
      fail(
        "fishc test: --coverage-reporter chooses how --coverage reports; give --coverage too",
      );
    if (reporter !== undefined && reporter !== "text" && reporter !== "lcov")
      fail(
        `fishc test: --coverage-reporter is 'text' or 'lcov', not '${reporter}'`,
      );
    const minRaw = values.min;
    if (minRaw !== undefined && values.coverage !== true)
      fail(
        "fishc test: --min sets a line coverage floor for --coverage; give --coverage too",
      );
    const minCoverage =
      minRaw === undefined
        ? undefined
        : (parseMinCoverage(minRaw) ??
          fail(
            `fishc test: --min takes a percentage from 0 to 100, not '${minRaw}'`,
          ));
    const sinceCommit = values.since;
    if (sinceCommit !== undefined) {
      const badSince = validateSinceCommit(sinceCommit);
      if (badSince !== undefined) fail(badSince!);
      options.since = sinceCommit;
    }
    if (
      values.coverage === true &&
      (values.watch === true || values.live === true || interpreting)
    )
      fail(
        "fishc test: --coverage counts a native build's run; it can't be given with --watch, --live or --interpret",
      );
    if (values.coverage === true) {
      options.coverage = reporter === "lcov" ? "lcov" : "text";
      options.coverageMin = minCoverage;
      options.coverageSince = sinceCommit;
    }
    const format = values.reporter;
    if (
      format !== undefined &&
      format !== "junit" &&
      format !== "json" &&
      format !== "github"
    )
      fail(
        `fishc test: --reporter is 'junit', 'json' or 'github', not '${format}'`,
      );
    if (
      format !== undefined &&
      (values.watch === true || values.live === true || values.coverage === true)
    )
      fail(
        "fishc test: --reporter writes one report on stdout; it can't be given with --watch, --live or --coverage",
      );
    if (format !== undefined) {
      options.reporter =
        format === "junit" ? "junit" : format === "json" ? "json" : "github";
      if (format === "github") GITHUB.store(true);
    }
    // Each mutant is a fresh native build of the same tests, so modes that change which tests run or
    // how are refused rather than half applied.
    const alone = [
      "watch",
      "live",
      "interpret",
      "check-unsafe",
      "coverage",
      "sim",
      "repeat",
      "failed",
      "shard",
      "update",
      "debug",
      "out",
    ];
    if (values.mutate === true && flags.some((k) => alone.includes(k)))
      fail(
        "fishc test: --mutate runs the tests against each mutant of the code; it can't be given with --watch, --interpret, --check-unsafe, --coverage, --sim, --repeat, --failed, --shard, --update or -g",
      );
    if (values["no-doc"] === true) options.docs = false;
    if (values["no-cache"] === true) options.noCache = true;
    if (values.timeout !== undefined)
      options.timeout =
        wholeNumber(values.timeout) ??
        fail(
          `fishc test: --timeout takes a whole number of milliseconds above 0, not '${values.timeout}'`,
        );
    if (values.jobs !== undefined)
      options.jobs =
        wholeNumber(values.jobs) ??
        fail(
          `fishc test: --jobs takes a whole number of tests above 0, not '${values.jobs}'`,
        );
    if (values.repeat !== undefined)
      options.repeat =
        wholeNumber(values.repeat) ??
        fail(
          `fishc test: --repeat takes a whole number of runs above 0, not '${values.repeat}'`,
        );
    if (values.repeat !== undefined && (values.sim === true || interpreting))
      fail(
        "fishc test: --repeat runs each native test again to find one that fails only sometimes; it can't be given with --sim or --interpret",
      );
    if (
      values.failed === true &&
      (file !== undefined ||
        values.shard !== undefined ||
        values.watch === true ||
        values.live === true)
    )
      fail(
        "fishc test: --failed runs every test that failed in the last run; it can't be given with a file, a filter, --shard, --watch or --live",
      );
    options.failed = values.failed === true;
    options.failOnSkip = values["fail-on-skip"] === true;
    options.update = values.update === true;
    // A run stopped early leaves its later tests' snapshots unreceived, which --update would delete.
    if (values.bail === true && options.update)
      fail(
        "fishc test: --bail stops before every test has run, so it can't be given with --update",
      );
    options.bail = values.bail === true;
    if (values.shard !== undefined)
      options.shard =
        parseShard(values.shard) ??
        fail(
          `fishc test: --shard takes <index>/<count>, the index from 1 to the count, as in '--shard 2/4', not '${values.shard}'`,
        );
    options.interpret = interpreting;
    options.checkUnsafe = values["check-unsafe"] === true;
    options.showOutput = values["show-output"] === true;
    options.linkUnits = values["link-units"];
    if (values.sim === true) {
      options.sim = true;
      if (values.seed !== undefined)
        options.seed =
          parseSimSeed(values.seed) ??
          fail(
            `fishc test: --seed takes an unsigned 64-bit integer, not '${values.seed}'`,
          );
      if (values.seeds !== undefined)
        options.seeds =
          wholeNumber(values.seeds) ??
          fail(
            `fishc test: --seeds takes a whole number above 0, not '${values.seeds}'`,
          );
      const u64Max: u64 =
        (1844674407370955161 as u64) * (10 as u64) + (5 as u64);
      if (u64Max - options.seed < ((options.seeds - 1) as u64))
        fail("fishc test: --seed + --seeds overflows unsigned 64-bit range");
    } else if (values.seeds !== undefined) {
      fail("fishc test: --seeds requires --sim");
    } else if (values.seed !== undefined) {
      // Without --sim, the seed is the one every property draws its inputs from.
      options.propSeed =
        parseSimSeed(values.seed) ??
        fail(
          `fishc test: --seed takes an unsigned 64-bit integer, not '${values.seed}'`,
        );
    }
    // The order's seed is the run's when one is given, so `--shuffle --seed <n>` repeats a run.
    if (values.shuffle === true)
      options.shuffle =
        values.seed !== undefined
          ? parseSimSeed(values.seed)!
          : (Math.floor(Math.random() * 4294967296) as u64);
    if (values.target !== undefined) {
      const triple = values.target!;
      if (
        debugging ||
        values.watch === true ||
        values.live === true ||
        values.interpret === true ||
        values.coverage === true
      )
        fail(
          "fishc test: --target builds the tests for another target and runs them there; it can't be given with -g, --watch, --live, --interpret or --coverage",
        );
      // FISH_SYSROOT is for building for another target, never the host's own.
      const fromEnv = process.env.FISH_SYSROOT ?? "";
      const sysroot =
        values.sysroot ??
        (triple !== hostTriple() && fromEnv !== "" ? fromEnv : undefined);
      try {
        let image = testImage(triple);
        if (image !== undefined && process.platform !== "darwin") {
          const id = (flag: string) =>
            new TextDecoder().decode(spawnSync("id", [flag]).stdout).trim();
          image!.user = `${id("-u")}:${id("-g")}`;
        }
        if (image !== undefined && which("docker") === null)
          fail(
            `fishc test: tests built for ${triple} run in Docker, and 'docker' isn't on PATH; install Docker, or test on a ${triple} machine`,
          );
        const resolved = resolveTarget(triple, sysroot);
        // A musl build links statically, so its tests need nothing from the image's libraries.
        options.target = triple.endsWith("-musl")
          ? staticTarget(resolved)
          : resolved;
        options.image = image;
      } catch (e) {
        fail(
          (e as { message: string }).message.replace(
            /^fishc build:/,
            "fishc test:",
          ),
        );
      }
    } else if (values.sysroot !== undefined)
      fail(
        "fishc test: --sysroot names the libraries a --target build links against; give --target too",
      );
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc test: no ${MANIFEST} here or in any directory above; tests run inside a package`,
      );
    if (debugging)
      process.exit(
        debugTests(
          sessionFor(),
          dirname(found!),
          file,
          values.out!,
          values.release === true,
        ),
      );
    if (values.watch === true || values.live === true) {
      options.live = values.live === true;
      const watched = await watchTests(
        sessionFor,
        dirname(found!),
        file,
        values.release === true,
        options,
      );
      process.exit(watched);
    }
    if (values.mutate === true) {
      const mutants = await mutatePackage(
        sessionFor,
        dirname(found!),
        file,
        values.release === true,
        options,
      );
      process.exit(mutants);
    }
    const code = await testPackage(
      sessionFor,
      dirname(found!),
      file,
      values.release === true,
      options,
    );
    process.exit(code);
  }
  if (command === "fuzz") {
    const usage = usageOf("fuzz");
    if (positionals.length > 1 && positionals[1] === "routes") {
      if (
        positionals.length > 3 ||
        flags.some((k) => k !== "panic" && k !== "runs" && k !== "seed") ||
        values.panic !== "unwind"
      )
        fail(usage);
      const runs =
        values.runs === undefined
          ? undefined
          : (wholeNumber(values.runs) ??
            fail(
              `fishc fuzz routes: --runs takes a whole number above 0, not '${values.runs}'`,
            ));
      const seed =
        values.seed === undefined
          ? undefined
          : (parseSimSeed(values.seed) ??
            fail(
              `fishc fuzz routes: --seed takes an unsigned 64-bit integer, not '${values.seed}'`,
            ));
      const entry = entryOf(
        positionals.length > 2 ? positionals[2] : undefined,
        "fuzz routes",
      );
      process.exit(fuzzRoutesOf(sessionFor(), entry, runs, seed));
    }
    const allowed = new Set([
      "panic",
      "runs",
      "max-time",
      "corpus",
      "artifacts",
      "replay",
      "no-asan",
      "list",
    ]);
    if (
      positionals.length > 3 ||
      flags.some((k) => !allowed.has(k)) ||
      values.panic !== "unwind"
    )
      fail(usage);
    let options: FuzzOptions = {
      asan: values["no-asan"] !== true,
      list: values.list === true,
    };
    if (values.runs !== undefined)
      options.runs =
        wholeNumber(values.runs) ??
        fail(
          `fishc fuzz: --runs takes a whole number above 0, not '${values.runs}'`,
        );
    const maxTime = values["max-time"];
    if (maxTime !== undefined)
      options.maxTime =
        wholeNumber(maxTime) ??
        fail(
          `fishc fuzz: --max-time takes a whole number of seconds above 0, not '${maxTime}'`,
        );
    if (values.corpus !== undefined) options.corpus = values.corpus;
    if (values.artifacts !== undefined) options.artifacts = values.artifacts;
    if (values.replay !== undefined) {
      if (!existsSync(values.replay) || !statSync(values.replay).isFile())
        fail(
          `fishc fuzz: replay file '${values.replay}' doesn't exist or isn't a regular file`,
        );
      options.replay = values.replay;
    }
    const first = positionals.length > 1 ? positionals[1] : undefined;
    const second = positionals.length > 2 ? positionals[2] : undefined;
    const isFile = first !== undefined && first.endsWith(".fsh");
    if (!isFile && second !== undefined) fail(usage);
    let dir: string;
    let files: string[] = [];
    let filter: string | undefined;
    if (isFile) {
      if (!existsSync(first!) || !statSync(first!).isFile())
        fail(`fishc fuzz: can't find file '${first!}'`);
      const full = resolve(first!);
      dir = dirname(full);
      files = [full];
      filter = second;
    } else {
      const found =
        findManifest(process.cwd()) ??
        fail(
          `fishc fuzz: no ${MANIFEST} here or in any directory above; give a .fsh file or run inside a package`,
        );
      dir = dirname(found!);
      let problems: string[] = [];
      files = fishFiles(dir, problems);
      for (const message of problems)
        console.error(message.replace(/^fishc fmt/, "fishc fuzz"));
      filter = first;
    }
    try {
      const code = await runFuzz(
        sessionFor(),
        dir,
        files,
        filter,
        isFile,
        isFile ? first : undefined,
        options,
      );
      process.exit(code);
    } catch (e) {
      console.error((e as { message: string }).message);
      process.exit(1);
    }
  }
  if (command === "bench") {
    const usage = usageOf("bench");
    const allowed = new Set([
      "panic",
      "list",
      "debug",
      "release",
      "save",
      "compare",
      "fail-above",
    ]);
    if (
      positionals.length > 3 ||
      flags.some((k) => !allowed.has(k)) ||
      values.panic !== "unwind"
    )
      fail(usage);
    if (values.debug === true && values.release === true)
      fail("fishc bench: cannot combine '--debug' and '--release'");
    if (
      values.list === true &&
      (values.save !== undefined ||
        values.compare !== undefined ||
        values["fail-above"] !== undefined)
    )
      fail(
        "fishc bench: '--list' cannot be combined with '--save', '--compare', or '--fail-above'",
      );
    let failAbove: f64 | undefined = undefined;
    if (values["fail-above"] !== undefined) {
      if (values.compare === undefined)
        fail("fishc bench: '--fail-above' requires '--compare'");
      const parsed = parseFloat(values["fail-above"]!);
      if (parsed === null || !(parsed! >= 0.0))
        fail(
          `fishc bench: '--fail-above ${values["fail-above"]!}' must be a non-negative number`,
        );
      failAbove = parsed!;
    }
    const first = positionals.length > 1 ? positionals[1] : undefined;
    const second = positionals.length > 2 ? positionals[2] : undefined;
    const isFile = first !== undefined && first.endsWith(".fsh");
    if (!isFile && second !== undefined) fail(usage);
    let dir: string;
    let files: string[] = [];
    let filter: string | undefined;
    if (isFile) {
      if (!existsSync(first!) || !statSync(first!).isFile())
        fail(`fishc bench: can't find file '${first!}'`);
      const full = resolve(first!);
      dir = dirname(full);
      files = [full];
      filter = second;
    } else {
      const found =
        findManifest(process.cwd()) ??
        fail(
          `fishc bench: no ${MANIFEST} here or in any directory above; give a .fsh file or run inside a package`,
        );
      dir = dirname(found!);
      let problems: string[] = [];
      files = fishFiles(dir, problems);
      for (const message of problems)
        console.error(message.replace(/^fishc fmt/, "fishc bench"));
      filter = first;
    }
    try {
      process.exit(
        runBenches(sessionFor(), dir, files, {
          filter,
          list: values.list === true,
          debug: values.debug === true,
          save: values.save,
          compare: values.compare,
          failAbove,
        }),
      );
    } catch (e) {
      console.error(`fishc bench: ${(e as { message: string }).message}`);
      process.exit(1);
    }
  }
  if (command === "bisect") {
    const usage = usageOf("bisect");
    const allowed = new Set([
      "panic",
      "bench",
      "good",
      "bad",
      "cmd",
      "bench-name",
      "runs",
      "threshold",
      "confidence",
      "json",
    ]);
    if (
      positionals.length > 1 ||
      flags.some((k) => !allowed.has(k)) ||
      values.panic !== "unwind" ||
      values.bench !== true ||
      values.good === undefined ||
      values.bad === undefined ||
      (values.cmd !== undefined && values["bench-name"] !== undefined)
    )
      fail(usage);
    let rules = defaultNoiseRules();
    if (values.runs !== undefined) {
      const parsed = parseInt(values.runs!);
      if (parsed === null || parsed! < 1)
        fail(
          `fishc bisect: '--runs ${values.runs!}' must be a positive integer`,
        );
      rules.runs = parsed! as usize;
      rules.maxRuns = rules.runs * 2 > 10 ? rules.runs * 2 : 10;
    }
    if (values.threshold !== undefined) {
      const parsed = parseFloat(values.threshold!);
      if (parsed === null || !(parsed! >= 0.0))
        fail(
          `fishc bisect: '--threshold ${values.threshold!}' must be a non-negative number`,
        );
      rules.thresholdPct = parsed!;
    }
    if (values.confidence !== undefined) {
      const parsed = parseFloat(values.confidence!);
      if (parsed === null || !(parsed! > 0.0 && parsed! < 100.0))
        fail(
          `fishc bisect: '--confidence ${values.confidence!}' must be between 0 and 100`,
        );
      rules.confidencePct = parsed!;
    }
    try {
      const report = bisectBench({
        cwd: process.cwd(),
        good: values.good!,
        bad: values.bad!,
        cmd: values.cmd,
        benchName: values["bench-name"],
        fishcBin: process.execPath,
        rules,
      });
      console.log(
        values.json === true
          ? formatBisectJson(report)
          : formatBisectText(report),
      );
      process.exit(0);
    } catch (e) {
      console.error(`fishc bisect: ${(e as { message: string }).message}`);
      process.exit(1);
    }
  }
  if (command === "publish") {
    const usage = usageOf("publish");
    const allowed = new Set([
      "panic",
      "dry-run",
      "allow-dirty",
      "attest",
      "sign-key",
      "submit",
      "fork",
      "yes",
    ]);
    const submitting = values.submit === true;
    if (
      positionals.length > 1 ||
      flags.some((k) => !allowed.has(k)) ||
      ((values.fork !== undefined || values.yes === true) && !submitting) ||
      (submitting && values["dry-run"] === true)
    )
      fail(usage);
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc publish: no ${MANIFEST} here or in any directory above; publish runs inside a package`,
      );
    const attestRequested =
      values.attest !== undefined ||
      values["sign-key"] !== undefined ||
      (process.env.FISH_SIGN_KEY !== undefined &&
        process.env.FISH_SIGN_KEY !== "");
    const publishKeyPath =
      values["sign-key"] ??
      process.env.FISH_SIGN_KEY ??
      process.env.FISH_SIGNING_KEY ??
      "";
    if (attestRequested && publishKeyPath === "")
      fail(
        "fishc publish: '--attest' needs an Ed25519 private key via '--sign-key <path>', FISH_SIGN_KEY, or FISH_SIGNING_KEY",
      );
    try {
      const packed = pack(found, values["allow-dirty"] === true);
      console.log(
        `packed ${packed.manifest.name} ${packed.manifest.version}: ${packed.files.length} files, ${Math.ceil((packed.bytes.length as f64) / 1024)} KiB, sha256 ${packed.sha256}`,
      );
      for (const f of packed.files) console.log(`  ${f}`);
      console.log(`wrote ${relative(process.cwd(), packed.file)}`);
      let provPath: string | undefined = undefined;
      let provSha256: string | undefined = undefined;
      if (attestRequested) {
        const key = loadSigningKey(publishKeyPath);
        const stmt = packageProvenanceStatement(
          packed,
          values["allow-dirty"] === true,
        );
        const env = signStatement(stmt, key);
        const outPath =
          values.attest !== undefined && values.attest !== ""
            ? resolve(values.attest!)
            : `${packed.file}.provenance.json`;
        provSha256 = writeProvenance(env, outPath);
        provPath = outPath;
        console.log(`wrote ${relative(process.cwd(), outPath)}`);
      }
      const deps = unsafeDependencies(packed.manifest);
      if (packed.unsafe.length === 0 && deps.length === 0)
        console.log(`no unsafe in ${packed.manifest.name} or its dependencies`);
      for (const u of packed.unsafe)
        console.log(`unsafe: ${u.file}:${u.line}:${u.col} ${u.what}`);
      for (const d of deps)
        console.log(`unsafe: the dependency '${d.name}' ${d.text} uses unsafe`);
      if (values["dry-run"] !== true) checkCompatible(packed);
      if (
        values["dry-run"] !== true &&
        sparseBase(registryUrl(packed.manifest)) !== undefined
      ) {
        if (submitting)
          fail(
            "fishc publish: --submit opens a pull request against a git index; a registry server takes the release itself",
          );
        console.log(
          `published ${packed.manifest.name} ${packed.manifest.version} to ${upload(packed, provSha256)}`,
        );
      } else if (values["dry-run"] !== true) {
        const prepared = prepare(packed, provPath);
        console.log(
          `prepared ${prepared.branch} in ${prepared.clone}: ${prepared.archive} and its index line`,
        );
        if (!submitting)
          console.log(
            `run 'fishc publish --submit' to push it to your fork and open a pull request`,
          );
        else {
          // Pushing and opening a pull request reach outside this machine, so they're asked for.
          const confirm = (question: string) =>
            values.yes === true ||
            /^y(es)?$/i.test((prompt(question) ?? "").trim());
          const { name, version } = packed.manifest;
          const body = `Publishes ${name} ${version}: its archive and index line, prepared by fishc publish.\n\n${prepared.line}`;
          console.log(
            `opened ${submit(prepared, registryUrl(packed.manifest), `${name} ${version}`, body, values.fork, confirm)}`,
          );
        }
      }
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc publish: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "audit") {
    const auditAllowed = new Set([
      "panic",
      "offline",
      "fix",
      "dry-run",
      "provenance",
      "artifact",
      "verify-key",
    ]);
    if (positionals.length > 1 || flags.some((k) => !auditAllowed.has(k)))
      fail(usageOf("audit"));
    if (values.provenance !== undefined) {
      if (values.fix === true || values["dry-run"] === true)
        fail(usageOf("audit"));
      const provPath = values.provenance!;
      const verifyKeyPath =
        values["verify-key"] ?? process.env.FISH_VERIFY_KEY ?? "";
      if (verifyKeyPath === "")
        fail(
          "fishc audit: '--provenance' needs an Ed25519 verification key via '--verify-key <path>' or FISH_VERIFY_KEY",
        );
      let artifactPath = values.artifact;
      if (artifactPath === undefined && provPath.endsWith(".provenance.json")) {
        const candidate = provPath.slice(
          0,
          (provPath.length - ".provenance.json".length) as i64,
        );
        if (existsSync(candidate)) artifactPath = candidate;
      }
      try {
        const key = loadVerifyKey(verifyKeyPath);
        const result = verifyProvenanceFile(provPath, artifactPath, key);
        for (const line of formatProvenanceReport(
          result,
          provPath,
          artifactPath,
        ))
          console.log(line);
        process.exit(result.ok ? 0 : 1);
      } catch (e) {
        fail(`fishc audit: ${(e as { message: string }).message}`);
      }
    }
    if (values.artifact !== undefined || values["verify-key"] !== undefined)
      fail(usageOf("audit"));
    if (values["dry-run"] === true && values.fix !== true)
      fail(usageOf("audit"));
    if (values.fix === true && values.offline === true)
      fail(
        "fishc audit: '--fix' updates from the registry and can't be used with '--offline'",
      );
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc audit: no ${MANIFEST} here or in any directory above; run it inside a package`,
      );
    let lockFile = join(dirname(found!), "fish.lock");
    let affected = false;
    try {
      const lockDir = lockDirFor(found!);
      lockFile = join(lockDir, "fish.lock");
      if (!existsSync(lockFile))
        fail(
          `fishc audit: there is no ${fromHere(lockFile)}; build the package once to write it`,
        );
      const audit = auditLock(lockDir, values.offline === true);
      const modules = join(dirname(found!), "node_modules");
      let npm: AdvisoryAudit | undefined = undefined;
      if (existsSync(modules))
        npm = auditNpm(dirname(found!), values.offline === true);
      if (values.fix === true) {
        const fixed = runAuditFix(
          found!,
          lockDir,
          fromHere(lockFile),
          audit,
          npm,
          fromHere(modules),
          process.cwd(),
          values["dry-run"] === true,
        );
        for (const line of fixed.lines) console.log(line);
        affected = fixed.remaining > 0;
      } else {
        for (const line of auditAdvisories(audit, fromHere(lockFile)))
          console.log(line);
        affected = audit.affected.length > 0;
        if (npm !== undefined) {
          for (const line of auditAdvisories(npm!, fromHere(modules), "npm"))
            console.log(line);
          if (npm!.affected.length > 0) affected = true;
        }
      }
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            fromHere(lockFile),
            existsSync(lockFile) ? readFileSync(lockFile, "utf8") : "",
          ),
        );
        process.exit(1);
      }
      fail(`fishc audit: ${(e as { message: string }).message}`);
    }
    process.exit(affected ? 1 : 0);
  }
  if (command === "dist") {
    if (
      positionals.length > 1 ||
      flags.some(
        (k) =>
          k !== "panic" && k !== "out" && k !== "locked" && k !== "offline",
      )
    )
      fail(usageOf("dist"));
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc dist: no ${MANIFEST} here or in any directory above; dist runs inside a package`,
      );
    let code: i64 = 0;
    try {
      const manifest = loadManifest(found, "entry");
      const targets: string[] =
        manifest.distTargets === undefined ? [] : [...manifest.distTargets];
      if (targets.length === 0)
        fail(
          `fishc dist: ${relative(process.cwd(), found)} lists no targets; add them as [dist] targets = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl"]`,
        );
      let passed: string[] = [];
      if (locked) passed.push("--locked");
      if (offline) passed.push("--offline");
      const out =
        values.out !== undefined
          ? resolve(values.out)
          : join(manifest.dir, "target", "dist");
      code = dist(process.execPath, manifest, targets, out, passed, (w) =>
        console.log(
          `wrote ${relative(process.cwd(), w.file)}, sha256 ${w.sha256}`,
        ),
      );
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc dist: ${(e as { message: string }).message}`);
    }
    process.exit(code);
  }
  if (command === "audit-unsafe") {
    if (
      positionals.length > 2 ||
      flags.some(
        (k) =>
          k !== "panic" && k !== "since" && k !== "offline" && k !== "locked",
      )
    )
      fail(usageOf("audit-unsafe"));
    const manifestFile =
      file === undefined
        ? (findManifest(process.cwd()) ??
          fail(
            `fishc audit-unsafe: no ${MANIFEST} here or in any directory above; give a file, or run it inside a package`,
          ))
        : undefined;
    let entry = file ?? "";
    let shownFile = entry;
    try {
      if (manifestFile !== undefined) {
        const manifest = loadManifest(manifestFile!, "entry");
        entry = join(manifest.dir, manifest.entry);
        shownFile = relative(process.cwd(), manifestFile!);
      }
      const since = values.since;
      // Read before loading, which may rewrite fish.lock.
      const earlierGiven =
        since !== undefined ? readFileSync(since!, "utf8") : undefined;
      let compilation = newCompilation(sessionFor());
      const loaded = load(compilation, entry);
      let audits = auditLoaded(loaded, relative(process.cwd(), entry));
      const packages: Ref<FishPackage[] | undefined> = loaded.fish;
      let changes: string[] | undefined = undefined;
      if (packages !== undefined) {
        const rootDir = packages[0]!.dir;
        const shared = workspaceOf(rootDir);
        const lockDir = shared !== undefined ? shared!.dir : rootDir;
        const earlier = earlierGiven ?? committedLock(lockDir);
        if (earlier !== undefined)
          changes = markChanges(audits, lockDir, earlier!);
      }
      for (const line of auditReport(
        audits,
        changes,
        since !== undefined ? fromHere(since!) : "the committed fish.lock",
      ))
        console.log(line);
    } catch (e) {
      if (e instanceof CompileError) {
        const shown = shownFile !== "" ? shownFile : entry;
        console.error(
          painted(
            e,
            shown,
            existsSync(shown) ? readFileSync(shown, "utf8") : "",
          ),
        );
        process.exit(1);
      }
      fail(`fishc audit-unsafe: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "capabilities") {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "since" && k !== "json")
    )
      fail(usageOf("capabilities"));
    const manifestFile =
      file === undefined
        ? (findManifest(process.cwd()) ??
          fail(
            `fishc capabilities: no ${MANIFEST} here or in any directory above; give a file, or run it inside a package`,
          ))
        : undefined;
    let entry = file ?? "";
    try {
      if (manifestFile !== undefined) {
        const manifest = loadManifest(manifestFile!, "entry");
        entry = join(manifest.dir, manifest.entry);
      }
      const since = values.since;
      const earlier =
        since !== undefined
          ? readCapabilities(readFileSync(since!, "utf8"))
          : undefined;
      let compilation = newCompilation(sessionFor());
      const loaded = load(compilation, entry);
      const report = capabilityReport(loaded, relative(process.cwd(), entry));
      if (values.json === true) console.log(JSON.stringify(report));
      else if (earlier !== undefined) {
        const changed = capabilitiesDiff(earlier!, report);
        if (changed.length === 0)
          console.log(`no capability changed since ${since!}`);
        for (const line of changed) console.log(line);
      } else for (const line of formatCapabilities(report)) console.log(line);
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            entry,
            existsSync(entry) ? readFileSync(entry, "utf8") : "",
          ),
        );
        process.exit(1);
      }
      fail(`fishc capabilities: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "vendor") {
    if (
      positionals.length > 1 ||
      flags.some((k) => k !== "panic" && k !== "dir" && k !== "check")
    )
      fail(usageOf("vendor"));
    try {
      const found = findManifest(process.cwd());
      const rootDir =
        found !== undefined
          ? (workspaceOf(dirname(found!))?.dir ?? dirname(found!))
          : process.cwd();
      const vendorDir =
        values.dir !== undefined
          ? resolve(values.dir!)
          : defaultVendorDir(rootDir);
      if (values.check === true) {
        const result = checkVendored(rootDir, vendorDir);
        if (!result.ok) {
          for (const problem of result.problems)
            console.error(`fishc vendor: ${problem}`);
          process.exit(1);
        }
        console.log(
          `verified ${result.checked} vendored ${result.checked === 1 ? "dependency" : "dependencies"} in ${result.vendorDir}`,
        );
        process.exit(0);
      }
      const result = vendorDependencies(rootDir, vendorDir);
      console.log(
        `vendored ${result.entries.length} ${result.entries.length === 1 ? "dependency" : "dependencies"} into ${result.vendorDir}`,
      );
      process.exit(0);
    } catch (e) {
      fail(`fishc vendor: ${(e as { message: string }).message}`);
    }
  }
  if (command === "licenses") {
    if (
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "json" && k !== "check")
    )
      fail(usageOf("licenses"));
    const dir = positionals.length > 1 ? positionals[1]! : ".";
    if (!existsSync(dir) || !statSync(dir).isDirectory())
      fail(`fishc licenses: '${dir}' isn't a directory`);
    let ok = true;
    try {
      const report = licensesReport(dir, values.check === true);
      if (values.json === true) console.log(formatLicensesJson(report));
      else for (const line of formatLicensesText(report)) console.log(line);
      ok = report.ok;
    } catch (e) {
      if (e instanceof CompileError) {
        const mf = findManifest(resolve(dir)) ?? join(resolve(dir), MANIFEST);
        console.error(
          painted(e, mf, existsSync(mf) ? readFileSync(mf, "utf8") : ""),
        );
        process.exit(1);
      }
      fail(`fishc licenses: ${(e as { message: string }).message}`);
    }
    process.exit(ok ? 0 : 1);
  }
  if (command === "boundaries") {
    if (
      positionals.length > 2 ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "json" &&
          k !== "locked" &&
          k !== "offline",
      )
    )
      fail(usageOf("boundaries"));
    let entryFile = file;
    if (entryFile === undefined) {
      const found =
        findManifest(process.cwd()) ??
        fail(
          `fishc boundaries: no ${MANIFEST} here or in any directory above; give a file to inspect`,
        );
      try {
        const m = loadManifest(found, "entry");
        entryFile = relative(process.cwd(), join(m.dir, m.entry));
      } catch (e) {
        if (e instanceof CompileError) {
          console.error(
            painted(
              e,
              relative(process.cwd(), found),
              readFileSync(found, "utf8"),
            ),
          );
          process.exit(1);
        }
        fail(`fishc boundaries: ${(e as { message: string }).message}`);
      }
    }
    let ok = true;
    try {
      const src = readFileSync(entryFile!, "utf8");
      let session = newSession();
      session.locking = { locked, offline };
      let compilation = newCompilation(session);
      const loaded = load(compilation, entryFile!, src);
      const report = inspectBoundaries(loaded);
      if (values.json === true) console.log(formatBoundariesJson(report));
      else for (const line of formatBoundariesText(report)) console.log(line);
      ok = report.ok;
    } catch (e) {
      if (e instanceof CompileError) {
        const src =
          entryFile !== undefined && existsSync(entryFile!)
            ? readFileSync(entryFile!, "utf8")
            : "";
        const shownFile = entryFile ?? "";
        console.error(
          formatError(e, shownFile, src, "error", colourOn(), ALL_ERRORS.load()),
        );
        process.exit(1);
      }
      fail(`fishc boundaries: ${(e as { message: string }).message}`);
    }
    process.exit(ok ? 0 : 1);
  }
  if (command === "package-graph") {
    if (
      positionals.length > 2 ||
      flags.some(
        (k) => k !== "panic" && k !== "json" && k !== "emit-plan",
      )
    )
      fail(usageOf("package-graph"));
    const targetDir = file ?? join(process.cwd(), "src");
    try {
      if (values["emit-plan"] === true) {
        const plan = generateWorkspacePlan(targetDir);
        if (values.json === true) {
          let memParts: string[] = [];
          for (const m of plan.members) {
            const depsJson = m.dependsOn
              .map((d) => JSON.stringify(d))
              .join(",");
            memParts.push(
              `{"packageName":${JSON.stringify(m.packageName)},"path":${JSON.stringify(m.path)},"fileCount":${m.fileCount},"dependsOn":[${depsJson}]}`,
            );
          }
          console.log(
            `{"ok":${plan.ok ? "true" : "false"},"members":[${memParts.join(",")}]}`,
          );
        } else {
          console.log(plan.rootManifestToml);
          for (const m of plan.members) {
            console.log(`# ${m.path}/fish.toml (${m.fileCount} files)`);
            console.log(m.manifestToml);
          }
        }
        process.exit(plan.ok ? 0 : 1);
      }
      const verified = verifyCompilerSplit(targetDir);
      if (values.json === true) {
        console.log(formatCompilerPackageGraphJson(verified.report));
      } else {
        for (const line of formatCompilerPackageGraphText(verified.report)) {
          console.log(line);
        }
      }
      process.exit(verified.ok ? 0 : 1);
    } catch (e) {
      fail(`fishc package-graph: ${(e as { message: string }).message}`);
    }
  }
  if (command === "add" || command === "update") {
    const usage = usageOf(command!);
    // --path and --git add a local or git package, named by its own fish.toml when no name is given.
    const local =
      command === "add" &&
      (values.path !== undefined || values.git !== undefined);
    const localFlags = ["path", "git", "rev", "rust"];
    if (
      positionals.length > 2 ||
      (command === "add" && file === undefined && !local) ||
      flags.some(
        (k) =>
          k !== "panic" &&
          !(command === "add" && localFlags.includes(k)) &&
          !(command === "update" && k === "dry-run"),
      )
    )
      fail(usage);
    if (
      values.rust === true &&
      (values.path !== undefined ||
        values.git !== undefined ||
        values.rev !== undefined)
    )
      fail(
        `fishc add: '--rust' adds a crate from crates.io; write one from a path or git into [rust-dependencies] by hand`,
      );
    if (values.rev !== undefined && values.git === undefined)
      fail(
        `fishc add: '--rev' pins a git dependency; give it with '--git <url>'`,
      );
    if (values.path !== undefined && values.git !== undefined)
      fail(
        `fishc add: a dependency comes from one place; give '--path' or '--git', not both`,
      );
    if (local && file !== undefined && file!.includes("@"))
      fail(
        `fishc add: a version range picks from the registry; a dependency from '--path' or '--git' takes none`,
      );
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc ${command ?? ""}: no ${MANIFEST} here or in any directory above; make a package with 'fishc new <name>' or 'fishc init'`,
      );
    try {
      // A workspace's root with no package of its own adds to a member, and updates the lock all of
      // its members share through the first.
      const around = workspaceAbove(dirname(found!));
      const bare =
        around !== undefined &&
        around!.file === realpathSync(found!) &&
        !around!.members.some((m) => m.dir === around!.dir);
      if (bare && command === "add")
        fail(
          `fishc add: the workspace's root holds no package; add to a member with -p <name>`,
        );
      if (bare && around!.members.length === 0)
        fail(`fishc update: the workspace has no members`);
      const manifest = loadManifest(
        bare ? join(around!.members[0]!.dir, MANIFEST) : found,
      );
      if (values.rust === true) {
        const at = file!.indexOf("@");
        const crate = at >= 0 ? file!.slice(0, at) : file!;
        const req = at >= 0 ? file!.slice(at + 1) : undefined;
        if (!validCrate(crate))
          fail(
            `fishc add: '${crate}' isn't a crate name: a letter or '_', then letters, digits, '_' and '-', at most 64 in all`,
          );
        if (
          manifest.rustDependencies !== undefined &&
          manifest.rustDependencies!.some((d) => d.name === crate)
        )
          fail(
            `fishc add: '${crate}' is already a Rust dependency in ${MANIFEST}`,
          );
        const added = rustDependencyLine(crate, req);
        const edited = withDependency(
          readFileSync(found, "utf8"),
          added.line,
          "rust-dependencies",
        );
        const read = readManifest(edited, manifest.dir).rustDependencies;
        if (read === undefined || !read!.some((d) => d.name === crate))
          fail(
            `fishc add: couldn't add '${crate}' to ${MANIFEST}; add it by hand`,
          );
        writeFileSync(found, edited);
        console.log(`added ${crate} ${added.written}`);
      } else if (local) {
        if (file !== undefined && !validName(file!))
          fail(`fishc add: '${file!}' isn't a package name: ${NAME_RULE}`);
        const added = localDependency(
          manifest.dir,
          file,
          values.path,
          values.git,
          values.rev,
        );
        if (manifest.dependencies.some((d) => d.name === added.name))
          fail(
            `fishc add: '${added.name}' is already a dependency in ${MANIFEST}`,
          );
        const edited = withDependency(readFileSync(found, "utf8"), added.line);
        if (
          !readManifest(edited, manifest.dir).dependencies.some(
            (d) => d.name === added.name,
          )
        )
          fail(
            `fishc add: couldn't add '${added.name}' to ${MANIFEST}; add it by hand`,
          );
        writeFileSync(found, edited);
        console.log(`added ${added.line}`);
      } else if (command === "add") {
        const at = file!.indexOf("@");
        const name = at >= 0 ? file!.slice(0, at) : file!;
        const range = at >= 0 ? file!.slice(at + 1) : undefined;
        if (!validName(name))
          fail(`fishc add: '${name}' isn't a package name: ${NAME_RULE}`);
        if (manifest.dependencies.some((d) => d.name === name))
          fail(`fishc add: '${name}' is already a dependency in ${MANIFEST}`);
        if (
          range !== undefined &&
          (range.trim() === "" ||
            /[\n\r"\\]/.test(range) ||
            parseRange(range) === undefined)
        )
          fail(
            `fishc add: '${range}' isn't a version range; write one as package.json does, as in ^1.2.0`,
          );
        const released = openIndex(registryUrl(manifest), true)
          .versions(name)
          .filter((e) => !e.yanked);
        let versions: Version[] = [];
        for (const e of released)
          versions.push({
            major: e.version.major,
            minor: e.version.minor,
            patch: e.version.patch,
            pre: [...e.version.pre],
          });
        const latest = maxSatisfying(versions, parseRange(range ?? "*")!);
        if (latest === undefined)
          fail(
            `fishc add: no version of '${name}' in the registry fits '${range ?? "*"}'`,
          );
        const written = range ?? `^${formatVersion(latest!)}`;
        const edited = withDependency(
          readFileSync(found, "utf8"),
          `${name} = { version = "${written}" }`,
        );
        // Written only once the result still reads as the manifest with the new dependency.
        if (
          !readManifest(edited, manifest.dir).dependencies.some(
            (d) => d.name === name,
          )
        )
          fail(
            `fishc add: couldn't add '${name}' to ${MANIFEST}; add it by hand`,
          );
        writeFileSync(found, edited);
        console.log(`added ${name} ${written}`);
        const chosen = released.find(
          (e) => formatVersion(e.version) === formatVersion(latest!),
        );
        if (chosen !== undefined && chosen.unsafe === true)
          console.error(`note: '${name}' ${chosen.text} uses unsafe`);
      } else {
        if (
          file !== undefined &&
          !bare &&
          !manifest.dependencies.some((d) => d.name === file && "version" in d)
        )
          fail(
            `fishc update: '${file}' isn't a dependency from the registry in ${MANIFEST}`,
          );
        let updating = cachedSession();
        updating.locking.update = file !== undefined ? new Set([file]) : "all";
        updating.locking.dryRun = values["dry-run"] === true;
        const changes = updateLock(
          join(manifest.dir, manifest.entry),
          updating.locking,
        );
        for (const c of changes) console.log(c);
        const shared = workspaceOf(manifest.dir);
        const lockShown = fromHere(
          join(shared !== undefined ? shared!.dir : manifest.dir, "fish.lock"),
        );
        if (changes.length === 0) console.log(`${lockShown} is up to date`);
        else if (values["dry-run"] === true)
          console.log(`--dry-run: ${lockShown} left as it was`);
        else console.log(`updated ${lockShown}`);
      }
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc ${command ?? ""}: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "remove") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf(command!));
    const found =
      findManifest(process.cwd()) ??
      fail(`fishc remove: no ${MANIFEST} here or in any directory above`);
    try {
      const around = workspaceAbove(dirname(found!));
      if (
        around !== undefined &&
        around!.file === realpathSync(found!) &&
        !around!.members.some((m) => m.dir === around!.dir)
      )
        fail(
          `fishc remove: the workspace's root holds no package; remove from a member with -p <name>`,
        );
      const manifest = loadManifest(found);
      const dep =
        manifest.dependencies.find((d) => d.name === file) ??
        fail(`fishc remove: '${file ?? ""}' isn't a dependency in ${MANIFEST}`);
      const edited = withoutDependency(readFileSync(found, "utf8"), dep);
      // Written only once the result reads as the manifest with just that dependency gone.
      const left = readManifest(edited, manifest.dir).dependencies;
      if (
        left.length + 1 !== manifest.dependencies.length ||
        left.some((d) => d.name === file)
      )
        fail(
          `fishc remove: couldn't remove '${file ?? ""}' from ${MANIFEST}; remove it by hand`,
        );
      writeFileSync(found, edited);
      console.log(`removed ${file ?? ""} from ${MANIFEST}`);
      // The lock keeps every other package where it was pinned, from the lock and the cache as a
      // build would, and drops what nothing reaches any more.
      const shared = workspaceOf(manifest.dir);
      if (
        existsSync(
          join(shared !== undefined ? shared!.dir : manifest.dir, "fish.lock"),
        )
      ) {
        let relocking = cachedSession();
        for (const c of updateLock(
          join(manifest.dir, manifest.entry),
          relocking.locking,
        ))
          console.log(c);
      }
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc remove: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "tree" || command === "why") {
    const why = command === "why";
    if (
      positionals.length !== (why ? 2 : 1) ||
      flags.some((k) => k !== "panic")
    )
      fail(usageOf(command!));
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc ${command ?? ""}: no ${MANIFEST} here or in any directory above`,
      );
    try {
      // A workspace's root with no package of its own draws every member's graph.
      const around = workspaceAbove(dirname(found!));
      const bare =
        around !== undefined &&
        around!.file === realpathSync(found!) &&
        !around!.members.some((m) => m.dir === around!.dir);
      let manifests: Manifest[] = [];
      if (bare)
        for (const m of around!.members)
          manifests.push(loadManifest(join(m.dir, MANIFEST)));
      else manifests.push(loadManifest(found));
      if (manifests.length === 0)
        fail(`fishc ${command ?? ""}: the workspace has no members`);
      const here = realpathSync(dirname(found!));
      let graph: Graph = {
        labels: new Map<string, string>(),
        dirs: new Map<string, string>(),
        edges: new Map<string, string[]>(),
      };
      let roots: string[] = [];
      for (const m of manifests) {
        // Resolved as a build would, from the lock and the cache, without writing the lock.
        let session = cachedSession();
        session.locking.dryRun = true;
        const packages = resolvePackages(join(m.dir, m.entry), session.locking);
        if (packages === undefined || packages!.length === 0) continue;
        roots.push(packages![0]!.dir);
        graphOf(graph, packages!, here, why);
      }
      if (why) {
        const dir =
          graph.dirs.get(file!) ??
          fail(`fishc why: '${file ?? ""}' isn't in the dependency graph`);
        for (const line of drawTree(graph, dir!)) console.log(line);
      } else {
        for (let i: usize = 0; i < roots.length; i++) {
          if (i > 0) console.log("");
          for (const line of drawTree(graph, roots[i]!)) console.log(line);
        }
      }
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc ${command ?? ""}: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "search") {
    if (
      positionals.length < 2 ||
      flags.some((k) => k !== "panic" && k !== "limit")
    )
      fail(usageOf(command!));
    const asked = values.limit ?? "10";
    if (!/^[1-9]\d{0,8}$/.test(asked))
      fail(`fishc search: --limit takes a number of packages, 1 or more`);
    const limit = parseInt(asked) ?? 10;
    const query = positionals.slice(1).join(" ");
    try {
      // Inside a package, its own [registry] is searched unless --registry or FISH_REGISTRY names another.
      const found = findManifest(process.cwd());
      const results = search(
        openIndex(
          chosenRegistry(
            found !== undefined ? loadManifest(found).registry : undefined,
          ),
          true,
        ),
        query,
      );
      if (results.length === 0)
        console.log(`no package in the registry matches '${query}'`);
      const shown = results.slice(0, limit);
      let width: usize = 0;
      for (const r of shown)
        width = Math.max(width, r.name.length + r.version.length + 5);
      for (const r of shown) {
        const head = `${r.name} = "${r.version}"`;
        console.log(
          r.description === ""
            ? head
            : `${head.padEnd(width)}    # ${r.description.replace(/\s+/g, " ")}`,
        );
      }
      if (results.length > shown.length)
        console.log(
          `... and ${results.length - shown.length} more; show them with --limit ${results.length}`,
        );
    } catch (e) {
      if (e instanceof CompileError) {
        const found = findManifest(process.cwd())!;
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc search: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "info") {
    if (positionals.length !== 2 || flags.some((k) => k !== "panic"))
      fail(usageOf(command!));
    const name = positionals[1]!;
    if (!validName(name))
      fail(`fishc info: '${name}' isn't a package name: ${NAME_RULE}`);
    try {
      // Inside a package, its own [registry] is read unless --registry or FISH_REGISTRY names another.
      const found = findManifest(process.cwd());
      const index = openIndex(
        chosenRegistry(
          found !== undefined ? loadManifest(found).registry : undefined,
        ),
        true,
      );
      const lines = info(index, name);
      if (lines.length === 0)
        fail(
          `fishc info: the registry '${index.url}' has no package '${name}'`,
        );
      for (const l of lines) console.log(l);
    } catch (e) {
      if (e instanceof CompileError) {
        const found = findManifest(process.cwd())!;
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc info: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "yank") {
    const usage = usageOf("yank");
    const allowed = new Set(["panic", "submit", "fork", "yes"]);
    const submitting = values.submit === true;
    if (
      positionals.length !== 2 ||
      flags.some((k) => !allowed.has(k)) ||
      ((values.fork !== undefined || values.yes === true) && !submitting)
    )
      fail(usage);
    const asked = positionals[1]!;
    const at = asked.indexOf("@");
    if (at < 1 || at === (asked.length as i64) - 1)
      fail(
        `fishc yank: name the version to yank as <name>@<version>, as in 'greet@1.0.0'`,
      );
    const name = asked.slice(0, at);
    const version = asked.slice(at + 1);
    if (!validName(name))
      fail(`fishc yank: '${name}' isn't a package name: ${NAME_RULE}`);
    try {
      // Inside a package, its own [registry] is used unless --registry or FISH_REGISTRY names another.
      const found = findManifest(process.cwd());
      const url = chosenRegistry(
        found !== undefined ? loadManifest(found).registry : undefined,
      );
      if (sparseBase(url) !== undefined) {
        if (submitting)
          fail(
            "fishc yank: --submit opens a pull request against a git index; a registry server yanks the version itself",
          );
        console.log(
          `yanked ${name} ${version} at ${yankOnServer(url, name, version)}`,
        );
      } else {
        const prepared = prepareYank(url, name, version);
        console.log(
          `prepared ${prepared.branch} in ${prepared.clone}: ${name} ${version} marked yanked in its index line`,
        );
        if (!submitting)
          console.log(
            `run 'fishc yank ${name}@${version} --submit' to push it to your fork and open a pull request`,
          );
        else {
          // Pushing and opening a pull request reach outside this machine, so they're asked for.
          const confirm = (question: string) =>
            values.yes === true ||
            /^y(es)?$/i.test((prompt(question) ?? "").trim());
          const body = `Yanks ${name} ${version}: its index line marked yanked, prepared by fishc yank. Builds that locked it keep it; new resolutions pass it by.\n\n${prepared.line}`;
          console.log(
            `opened ${submit(prepared, url, `yank ${name} ${version}`, body, values.fork, confirm)}`,
          );
        }
      }
    } catch (e) {
      if (e instanceof CompileError) {
        const found = findManifest(process.cwd())!;
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc yank: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "login") {
    const usage = usageOf("login");
    const allowed = new Set(["panic", "token", "no-keychain"]);
    if (positionals.length > 2 || flags.some((k) => !allowed.has(k)))
      fail(usage);
    let rawToken = "";
    try {
      const found = findManifest(process.cwd());
      const target =
        positionals.length === 2
          ? positionals[1]!
          : chosenRegistry(
              found !== undefined ? loadManifest(found).registry : undefined,
            );
      if (values.token !== undefined) {
        rawToken = values.token!;
      } else if (process.stdout.isTTY === true) {
        rawToken = (prompt("token: ") ?? "").trim();
      } else {
        rawToken = new TextDecoder().decode(readFileSync(0)).trim();
      }
      const saved = saveRegistryToken(
        target,
        rawToken,
        values["no-keychain"] !== true,
      );
      console.log(`logged in to ${saved.origin} (stored in ${saved.storage})`);
    } catch (e) {
      fail(
        redactSecret(
          `fishc login: ${(e as { message: string }).message}`,
          rawToken !== "" ? rawToken : undefined,
        ),
      );
    }
    process.exit(0);
  }
  if (command === "logout") {
    const usage = usageOf("logout");
    const allowed = new Set(["panic", "no-keychain"]);
    if (positionals.length > 2 || flags.some((k) => !allowed.has(k)))
      fail(usage);
    try {
      const found = findManifest(process.cwd());
      const target =
        positionals.length === 2
          ? positionals[1]!
          : chosenRegistry(
              found !== undefined ? loadManifest(found).registry : undefined,
            );
      const done = removeRegistryToken(target, values["no-keychain"] !== true);
      if (done.removed) console.log(`logged out of ${done.origin}`);
      else console.log(`no saved token for ${done.origin}`);
    } catch (e) {
      fail(`fishc logout: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "outdated") {
    if (positionals.length !== 1 || flags.some((k) => k !== "panic"))
      fail(usageOf(command!));
    const found =
      findManifest(process.cwd()) ??
      fail(`fishc outdated: no ${MANIFEST} here or in any directory above`);
    try {
      // A workspace's root with no package of its own lists every member's dependencies.
      const around = workspaceAbove(dirname(found!));
      const bare =
        around !== undefined &&
        around!.file === realpathSync(found!) &&
        !around!.members.some((m) => m.dir === around!.dir);
      let manifests: Manifest[] = [];
      if (bare)
        for (const m of around!.members)
          manifests.push(loadManifest(join(m.dir, MANIFEST)));
      else manifests.push(loadManifest(found));
      if (manifests.length === 0)
        fail(`fishc outdated: the workspace has no members`);
      let deps: Dependency[] = [];
      for (const m of manifests)
        for (const d of m.dependencies) deps.push(d.clone());
      const shared = workspaceOf(manifests[0]!.dir);
      const rows = outdatedDependencies(
        deps,
        shared !== undefined ? shared!.dir : manifests[0]!.dir,
        registryUrl(manifests[0]!),
      );
      if (rows.length === 0)
        console.log("every dependency from the registry is up to date");
      else {
        let table = [["name", "current", "wanted", "latest"]];
        for (const r of rows)
          table.push([r.name, r.current, r.wanted, r.latest]);
        let widths: usize[] = [0, 0, 0];
        for (const row of table)
          for (let i: usize = 0; i < 3; i++)
            widths[i] = Math.max(widths[i]!, row[i]!.length);
        for (const row of table)
          console.log(
            `${row[0]!.padEnd(widths[0]! + 2)}${row[1]!.padEnd(widths[1]! + 2)}${row[2]!.padEnd(widths[2]! + 2)}${row[3]!}`,
          );
      }
    } catch (e) {
      if (e instanceof CompileError) {
        console.error(
          painted(
            e,
            relative(process.cwd(), found),
            readFileSync(found, "utf8"),
          ),
        );
        process.exit(1);
      }
      fail(`fishc outdated: ${(e as { message: string }).message}`);
    }
    process.exit(0);
  }
  if (command === "new" || command === "init") {
    const usage = usageOf(command!);
    // `--lib` arrives as `--lib=static`; only the bare flag asks for a library package.
    const lib = given.includes("--lib");
    const extra = flags.some(
      (k) => k !== "panic" && k !== "template" && !(lib && k === "lib"),
    );
    if (
      positionals.length > 2 ||
      extra ||
      given.some((a) => a.startsWith("--lib=")) ||
      (command === "new" && file === undefined)
    )
      fail(usage);
    const dir = command === "new" ? join(process.cwd(), file!) : process.cwd();
    const fromNpm =
      command === "init" && file === undefined
        ? packageIdentity(join(dir, "package.json")).name
        : undefined;
    const name = file ?? fromNpm ?? basename(dir);
    if (fromNpm !== undefined && !validName(name))
      fail(
        `fishc init: package.json's name '${name}' isn't a package name: ${NAME_RULE}; give one, as in 'fishc init my-app'`,
      );
    if (!validName(name)) {
      fail(
        command === "init" && file === undefined
          ? `fishc init: this directory's name '${name}' isn't a package name: ${NAME_RULE}; give one, as in 'fishc init my-app'`
          : `fishc ${command ?? ""}: '${name}' isn't a package name: ${NAME_RULE}`,
      );
    }
    if (command === "new" && !vacant(dir))
      fail(
        `fishc new: '${file ?? ""}' already exists and isn't empty; choose another name, or run 'fishc init' inside it`,
      );
    if (command === "init" && existsSync(join(dir, MANIFEST)))
      fail(`fishc init: there is already a ${MANIFEST} here`);
    const chosen = values.template;
    const template =
      chosen !== undefined ? templateFor(chosen, name) : undefined;
    if (chosen !== undefined && template === undefined)
      fail(
        `fishc ${command ?? ""}: there is no template '${chosen}'; the templates are ${TEMPLATES.join(", ")}`,
      );
    // Beside a package.json, its name, version and dependencies carry over.
    const npm = command === "init" ? npmDependencies(dir) : undefined;
    const isLib = lib || (template !== undefined && template.lib === true);
    const kind = isLib ? "library " : "";
    if (npm === undefined) {
      createPackage(dir, name, isLib, template);
      console.log(
        `created the ${kind}package '${name}'${command === "new" ? ` in ${file ?? ""}/` : ""}`,
      );
    } else {
      const version = packageIdentity(join(dir, "package.json")).version;
      const kept =
        version !== undefined &&
        versionForm(version) &&
        parseVersion(version) !== undefined
          ? version
          : "0.1.0";
      const notes = dependencyNotes(npm);
      createPackage(
        dir,
        name,
        isLib,
        template,
        kept,
        notes.lines.map((l) => `${l}\n`).join(""),
      );
      console.log(
        `created the ${kind}package '${name}' ${kept} from package.json`,
      );
      const problem = npm.problem;
      if (problem !== undefined && problem !== "")
        console.error(`note: ${problem}`);
      if (notes.missing.length > 0)
        console.log(
          `no Fish counterpart, noted in ${MANIFEST}: ${notes.missing.join(", ")}`,
        );
    }
    process.exit(0);
  }
  const profiledPanic = profiled?.panic;
  const panicName =
    Bun.argv.some((a) => a === "--panic" || a.startsWith("--panic=")) ||
    profiledPanic === undefined
      ? values.panic
      : profiledPanic === "abort"
        ? "abort"
        : "unwind";
  const panic: Panic = panicName === "abort" ? "abort" : "unwind";
  const libName = values.lib;
  const lib: Library | undefined =
    libName === undefined
      ? undefined
      : libName === "shared"
        ? "shared"
        : "static";
  const release = values.release === true;
  const size = values["release-size"] === true;
  // A `--copies` build reports what is live at each place beside what it copies there.
  const leaks = values.leaks === true || values.copies === true;
  if (values.opt !== undefined && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--opt' sets a build's optimization level; build with 'fishc build --opt=<level>'`,
    );
  if (
    values.opt !== undefined &&
    !["0", "1", "2", "3", "s", "z"].includes(values.opt!)
  )
    fail(`fishc build: '--opt' takes 0, 1, 2, 3, s or z, not '${values.opt!}'`);
  const opt = values.opt ?? profiled?.opt;
  // `-g`, or a profile's `debug = true`.
  const debugInfo = values.debug === true || profiled?.debug === true;
  if (size && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--release=size' tunes a build's binary for size; build with 'fishc build --release=size'`,
    );
  if (values.lto !== undefined && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--lto' tunes a release build's link-time optimization; build with 'fishc build --release --lto=thin'`,
    );
  if (values.profile === true && values["heap-profile"] === true)
    fail(
      `fishc ${command ?? ""}: '--profile' and '--heap-profile' each instrument the program on their own; build with one of them`,
    );
  if (values.leaks === true && values["heap-profile"] === true)
    fail(
      `fishc ${command ?? ""}: '--leaks' and '--heap-profile' each keep a header on every block; build with one of them`,
    );
  if (
    values["trace-runtime"] === true &&
    (values.profile === true || values["heap-profile"] === true)
  )
    fail(
      `fishc ${command ?? ""}: '--trace-runtime' and '${values.profile === true ? "--profile" : "--heap-profile"}' each instrument the program on their own; build with one of them`,
    );
  if (values.copies === true && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--copies' counts what a program copies; build it with 'fishc build --copies' and run that`,
    );
  if (
    values.copies === true &&
    (values.profile === true ||
      values["heap-profile"] === true ||
      values["trace-runtime"] === true)
  )
    fail(
      "fishc build: '--copies' instruments the program on its own; leave out '--profile', '--heap-profile' and '--trace-runtime'",
    );
  const profile: Profiling =
    values.copies === true
      ? "copies"
      : values.profile === true
        ? true
        : values["heap-profile"] === true
          ? "heap"
          : values["trace-runtime"] === true
            ? "trace"
            : false;
  if (
    (values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined) &&
    command !== "build"
  )
    fail(
      `fishc ${command ?? ""}: profile-guided optimization is a build's; build with 'fishc build --pgo-instrument', run the binary it writes, then 'fishc build --release --pgo default.profraw' (or 'fishc build --release --pgo-from profile.pprof')`,
    );
  const paths: Ref<string[] | undefined> = values["watch-path"];
  const watching =
    values.clear === true ||
    values.debounce !== undefined ||
    paths !== undefined ||
    values.verify === true;
  if (watching && (command !== "watch" || values.check === true))
    fail(
      `fishc ${command ?? ""}: '--clear', '--debounce', '--verify' and '--watch <path>' are 'fishc watch' flags for rebuilding a program; 'fishc watch --check' and other commands take none of them`,
    );
  const debounce = values.debounce;
  if (debounce !== undefined && !/^[0-9]{1,9}$/.test(debounce))
    fail(
      `fishc watch: '--debounce' takes the settle delay in milliseconds, a whole number, not '${debounce}'`,
    );
  const cpu = values["target-cpu"];
  if (cpu !== undefined && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--target-cpu' tunes a release build's binary for a CPU; build with 'fishc build --release --target-cpu <cpu>'`,
    );
  if (cpu !== undefined && !release)
    fail("fishc build: '--target-cpu' tunes a release build; add '--release'");
  const extra: string[] = paths !== undefined ? paths.slice() : [];
  for (const p of extra)
    if (existsSync(p) && statSync(p).isDirectory())
      fail(
        `fishc watch: '--watch ${p}' names a directory; name each file to watch`,
      );
  const allocator = values.allocator;
  if (allocator !== undefined && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--allocator' chooses the allocator a built binary links; build with 'fishc build --allocator=mimalloc|jemalloc|fish', then run the binary it writes`,
    );
  if (allocator !== undefined && !ALLOCATORS.includes(allocator))
    fail(
      `fishc build: '--allocator' takes mimalloc, jemalloc or fish, not '${allocator}'; leave it out for the system allocator`,
    );
  if (values.sanitize !== undefined && command !== "build")
    fail(
      `fishc ${command ?? ""}: '--sanitize' instruments a build; build with 'fishc build --sanitize address|thread|undefined|memory|ownership', then run the binary it writes`,
    );
  if (
    (values.attach !== undefined || values.core !== undefined) &&
    command !== "debug"
  )
    fail(
      `fishc ${command ?? ""}: '--attach' and '--core' apply only to 'fishc debug'`,
    );
  if (
    command === "debug" &&
    (values.attach !== undefined || values.core !== undefined)
  ) {
    const mode = (() => {
      try {
        const parsed = parseDebugMode(
          values.attach,
          values.core,
          values.symbols,
          positionals.slice(1),
          flags,
          values.panic,
        );
        validateDebugTarget(parsed);
        return parsed;
      } catch (e) {
        return fail((e as { message: string }).message);
      }
    })();
    const lldb =
      which("lldb") ??
      fail(
        "fishc debug: no lldb on PATH; install LLVM's lldb, or on macOS the Xcode command line tools",
      );
    const binaryPath =
      mode.kind === "core" ? mode.binary : processBinaryPath(mode.pid);
    if (mode.kind === "attach") {
      const pre = preflightAttach(mode.pid, binaryPath);
      if (!pre.ok) {
        console.error(pre.error!);
        process.exit(1);
      }
      if (pre.warning !== undefined) console.error(pre.warning!);
    }
    const fallbackSearchPaths: string[] =
      mode.symbolsDir !== undefined ? [resolve(mode.symbolsDir!)] : [];
    const debugInfo: DebugInfoResult =
      binaryPath !== undefined
        ? findSplitDebugInfo(binaryPath!, mode.symbolsDir, [])
        : {
            buildId: undefined,
            symbolFile: undefined,
            searchPaths: fallbackSearchPaths,
            embedded: false,
            warning:
              mode.kind === "attach"
                ? `fishc debug: could not determine executable path for PID ${mode.pid}; pass '--symbols <dir>' if split debug info is needed`
                : undefined,
          };
    if (debugInfo.warning !== undefined) console.error(debugInfo.warning!);
    const scratch = scratchDir("fishc-debug-");
    const rules = join(scratch, "fish_lldb.py");
    let code = 1;
    try {
      writeFileSync(rules, LLDB_RULES);
      const lldbArgs = buildLldbArgs(mode, rules, debugInfo);
      code = ranProgram(lldb, lldbArgs);
      if (code !== 0 && mode.kind === "attach") {
        const hint = diagnoseAttachError(
          "attach failed",
          mode.pid,
          process.platform,
          readYamaPtraceScope(),
        );
        if (hint !== undefined) console.error(hint!);
      }
    } catch (e) {
      console.error((e as { message: string }).message);
    } finally {
      rmSync(scratch, { recursive: true, force: true });
    }
    process.exit(code);
  }
  let target = file;
  let out = values.out;
  // With no file, the package around the working directory is built, as cargo builds one.
  if (
    (command === "build" ||
      command === "check" ||
      command === "run" ||
      command === "watch" ||
      command === "dev" ||
      command === "debug") &&
    file === undefined &&
    lib === undefined &&
    values.npm !== true
  ) {
    const found =
      findManifest(process.cwd()) ??
      fail(
        `fishc ${command ?? ""}: no ${MANIFEST} here or in any directory above; give a file to build, or make a package with 'fishc new <name>' or 'fishc init'`,
      );
    try {
      const manifest = loadManifest(found, "entry");
      // An entry inside a package nested here would build as that package's program.
      const holder = findManifest(
        dirname(realpathSync(join(manifest.dir, manifest.entry))),
      );
      if (holder !== undefined && realpathSync(holder) !== realpathSync(found!))
        throw fieldError(found, "entry", "manifest.entryInPackage", [
          manifest.entry,
          loadManifest(holder).name,
        ]);
      target = relative(process.cwd(), join(manifest.dir, manifest.entry));
      refreshImports(manifest.dir);
      if (out === undefined)
        out = join(
          manifest.dir,
          "target",
          release ? "release" : "debug",
          manifest.name,
        );
      if (
        values["emit-llvm"] !== true &&
        command !== "check" &&
        values.check !== true
      )
        mkdirSync(dirname(out), { recursive: true });
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      if ((command === "build" || command === "check") && values.json === true)
        console.log(
          diagnosticsJson(
            [e],
            "error",
            relative(process.cwd(), found!),
            readFileSync(found!, "utf8"),
          ),
        );
      else
        console.error(
          painted(
            e,
            relative(process.cwd(), found!),
            readFileSync(found!, "utf8"),
          ),
        );
      process.exit(1);
    }
  }
  const llvm = values["emit-llvm"] === true;
  const asJson = values.json === true;
  if (
    asJson &&
    command === "build" &&
    (llvm ||
      values["emit-bc"] === true ||
      values["emit-c"] === true ||
      values["emit-ptx"] === true ||
      values["emit-spirv"] === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.target === "js")
  )
    fail(
      "fishc build: '--json' prints a build's errors and warnings as JSON on stdout, which '--emit-llvm' prints IR to and js, mobile, addon and Python module builds don't report through yet; leave it out",
    );
  if (asJson && command === "check" && values.portable === true)
    fail(
      "fishc check: '--json' prints a check's errors and warnings as JSON on stdout, which '--portable' doesn't report through yet; leave one out",
    );
  if (
    values.sbom === true &&
    (command !== "build" ||
      llvm ||
      values["emit-bc"] === true ||
      values["emit-c"] === true ||
      values["emit-ptx"] === true ||
      values["emit-spirv"] === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.target === "js")
  )
    fail(
      "fishc build: '--sbom' writes a bill of materials beside the binary or library a build links; leave it out of other builds and commands",
    );
  const signingRequested = values.sign !== undefined;
  const signOut = values["sign-out"];
  if (signOut !== undefined && !signingRequested)
    fail(
      "fishc build: '--sign-out' chooses where '--sign' writes its signature; add '--sign <key>'",
    );
  if (
    signingRequested &&
    (command !== "build" ||
      llvm ||
      values["emit-bc"] === true ||
      values["emit-asm"] === true ||
      values["emit-obj"] === true ||
      values["emit-c"] === true ||
      values["emit-ptx"] === true ||
      values["emit-spirv"] === true ||
      values["emit-ast"] === true ||
      values["emit-types"] === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.target === "js" ||
      values.target === "wasm32-wasip2")
  )
    fail(
      "fishc build: '--sign' signs a compiled binary with Ed25519; leave it out of other builds and commands",
    );
  const attestRequested = values.attest !== undefined;
  const signKeyOpt = values["sign-key"];
  if (
    signKeyOpt !== undefined &&
    !attestRequested &&
    !signingRequested &&
    command === "build"
  )
    fail(
      "fishc build: '--sign-key' chooses the Ed25519 private key for '--attest' or '--sign'; add '--attest' or '--sign'",
    );
  if (
    attestRequested &&
    (command !== "build" ||
      llvm ||
      values["emit-bc"] === true ||
      values["emit-asm"] === true ||
      values["emit-obj"] === true ||
      values["emit-c"] === true ||
      values["emit-ptx"] === true ||
      values["emit-spirv"] === true ||
      values["emit-ast"] === true ||
      values["emit-types"] === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.target === "js" ||
      values.target === "wasm32-wasip2")
  )
    fail(
      "fishc build: '--attest' writes a signed SLSA provenance statement beside a compiled binary; leave it out of other builds and commands",
    );
  const deny = values["deny-warnings"] === true;
  if (deny && command !== "build" && command !== "check")
    fail(
      `fishc ${command ?? ""}: '--deny-warnings' fails a build or check that reports a warning; pass it to 'fishc build' or 'fishc check'`,
    );
  if (
    deny &&
    (values.mobile !== undefined ||
      values.app !== undefined ||
      values.addon === true ||
      values.npm === true)
  )
    fail(
      "fishc build: '--deny-warnings' fails a build that reports a warning, and mobile and addon builds don't report through it yet; leave it out",
    );
  const asm = values["emit-asm"] === true;
  if (
    tracing &&
    (asm ||
      values["emit-bc"] === true ||
      values["emit-obj"] === true ||
      values["emit-c"] === true ||
      values["emit-ptx"] === true ||
      values["emit-spirv"] === true ||
      values["emit-ast"] === true ||
      values["emit-types"] === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.target === "js" ||
      values.target === "wasm32-wasip2")
  )
    fail(
      "fishc build: '--trace-comptime' traces a build of a binary, a library or its IR; leave it out of other builds",
    );
  if (tracing && traceFormat === "json" && (asJson || llvm))
    fail(
      "fishc build: '--trace-format json' prints the trace on stdout, which '--json' and '--emit-llvm' print to already; leave one out",
    );
  if (command === "build") {
    const buildAllowed = new Set([
      "out",
      "release",
      "release-size",
      "lto",
      "opt",
      "debug",
      "panic",
      "link",
      "linker",
      "prebuilt",
      "leaks",
      "copies",
      "sim",
      "profile",
      "heap-profile",
      "trace-runtime",
      "pgo-instrument",
      "pgo",
      "pgo-from",
      "target",
      "target-cpu",
      "sysroot",
      "allocator",
      "sanitize",
      "lib",
      "static",
      "dockerfile",
      "expose",
      "ca-certs",
      "sbom",
      "sign",
      "sign-out",
      "attest",
      "sign-key",
      "deny-warnings",
      "json",
      "emit-llvm",
      "emit-bc",
      "emit-asm",
      "emit-obj",
      "emit-c",
      "emit-ptx",
      "emit-spirv",
      "emit-unit-manifest",
      "runtime-unit-obj",
      "emit-ast",
      "emit-types",
      "mobile",
      "app",
      "python",
      "pg-extension",
      "wasm-ui",
      "islands",
      "addon",
      "cache",
      "npm",
      "npm-name",
      "npm-version",
      "npm-platform-pkg",
      "arena",
      "locked",
      "offline",
      "timings",
      "timings-functions",
      "timings-json",
      "no-check-cache",
      "check-all",
      "sandbox",
      "allow-cap",
      "backend",
      "flag",
      "comptime-steps",
      "comptime-depth",
      "layout-seed",
      "move-workers",
      "check-workers",
      "runtime-unit",
      "overflow-checks",
      "verify-contracts",
      "trace-comptime",
      "trace-format",
      "trace-filter",
      "error-format",
      "all-errors",
      "explain-errors",
      "hot-patch",
      "fn-reach",
    ]);
    if (flags.some((k) => !buildAllowed.has(k))) fail(usageOf("build"));
  }
  const ltoMode = (() => {
    try {
      return parseLtoMode(values.lto);
    } catch (e) {
      fail((e as { message: string }).message);
    }
  })();
  if (command === "build") {
    const ltoCheck: ThinLtoCheck = {
      lto: ltoMode,
      release,
      size,
      linker: values.linker,
      target: values.target,
      emitC: values["emit-c"] === true,
      emitLlvm: llvm,
      emitAsm: asm,
      emitObj: values["emit-obj"] === true,
      lib: libName,
      app: values.app !== undefined,
      mobile: values.mobile !== undefined,
      python: values.python === true,
      pgExtension: values["pg-extension"] === true,
      wasmUi: values["wasm-ui"] === true,
      npm: values.npm === true,
      addon: values.addon === true,
    };
    try {
      validateThinLto(ltoCheck);
    } catch (e) {
      fail((e as { message: string }).message);
    }
  }
  if (command === "build" && values["emit-bc"] === true) {
    if (
      target === undefined ||
      (panicName !== "unwind" && panicName !== "abort") ||
      !flags.every((k) => EMIT_BC_FLAGS.includes(k))
    ) {
      fail(
        "fishc build: '--emit-bc' writes LLVM 15+ bitcode for a Fish program; give a file and no more than -o, --release, -g, --panic, --deny-warnings, --locked, --offline and --flag",
      );
    }
    const written = values.out ?? `${out ?? stem(target!)}.bc`;
    process.exit(
      emitBcFile(
        sessionFor,
        target!,
        written,
        release,
        values.debug === true,
        panicName === "abort" ? "abort" : "unwind",
        deny,
      ),
    );
  }
  if (command === "build" && values["emit-c"] === true) {
    if (
      target === undefined ||
      !flags.every((k) => EMIT_C_FLAGS.includes(k))
    ) {
      fail(
        "fishc build: '--emit-c' writes portable C11 for a Fish program; give a file and no more than -o, --release, --overflow-checks, --deny-warnings, --locked, --offline and --flag",
      );
    }
    const written = values.out ?? `${out ?? stem(target!)}.c`;
    const overflowOn =
      values["overflow-checks"] === true ? true : !release;
    process.exit(
      emitCFile(sessionFor, target!, written, release, overflowOn, deny),
    );
  }
  if (
    command === "build" &&
    (values["emit-ptx"] === true || values["emit-spirv"] === true)
  ) {
    const emitPtx = values["emit-ptx"] === true;
    const emitSpirv = values["emit-spirv"] === true;
    if (
      target === undefined ||
      (emitPtx && emitSpirv) ||
      !flags.every((k) => EMIT_GPU_FLAGS.includes(k))
    ) {
      fail(
        "fishc build: '--emit-ptx' and '--emit-spirv' compile '@kernel' functions for GPU; give one of them, a file, and no more than -o, --release, --deny-warnings, --locked, --offline and --flag",
      );
    }
    const gpuTarget: GpuTarget = emitPtx ? "ptx" : "spirv";
    const written =
      values.out ??
      `${out ?? stem(target!)}.${emitPtx ? "ptx" : "spirv.ll"}`;
    process.exit(emitGpuFile(sessionFor, target!, written, gpuTarget, deny));
  }
  if (command === "build" && (asm || values["emit-obj"] === true)) {
    const triple = values.target;
    const special =
      triple !== undefined &&
      (isWasm(triple) ||
        isBareMetal(triple) ||
        isUnikernel(triple) ||
        isLambda(triple) ||
        isWindows(triple) ||
        triple === "js");
    if (
      target === undefined ||
      (asm && values["emit-obj"] === true) ||
      special ||
      (panicName !== "unwind" && panicName !== "abort") ||
      !flags.every((k) => EMIT_FLAGS.includes(k))
    ) {
      fail(
        "fishc build: '--emit-asm' and '--emit-obj' each write one file compiled from the program's IR, for this machine or a --target of macOS or Linux; give one of them, with no more than -o, --release, -g, --panic, --target, --sysroot, --locked, --offline and --flag",
      );
    }
    // Beside the binary the build would write: `<name>.s` or `<name>.o`.
    const written = values.out ?? `${out ?? stem(target!)}.${asm ? "s" : "o"}`;
    const fromEnv = process.env.FISH_SYSROOT ?? "";
    const sysroot =
      values.sysroot ??
      (triple !== undefined && triple !== hostTriple() && fromEnv !== ""
        ? fromEnv
        : undefined);
    const runtimeUnitObj = values["runtime-unit-obj"] === true;
    process.exit(
      emitFile(
        sessionFor,
        target!,
        written,
        asm,
        release,
        debugInfo,
        panic,
        triple,
        sysroot,
        lib !== undefined || runtimeUnitObj,
        runtimeUnitObj,
      ),
    );
  }
  if (
    command === "build" &&
    (values["emit-ast"] === true || values["emit-types"] === true)
  ) {
    if (
      target === undefined ||
      file === undefined ||
      (values["emit-ast"] === true && values["emit-types"] === true) ||
      !flags.every(
        (k) => k === "emit-ast" || k === "emit-types" || k === "panic",
      )
    )
      fail(
        "fishc build: '--emit-ast' prints a file's parsed tree and '--emit-types' each of its expressions' types; give one of them and a file, with no other flags",
      );
    const src = readFileSync(target!, "utf8");
    try {
      if (values["emit-ast"] === true) console.log(astDump(src));
      else {
        let looked: string[] = [];
        // Not a plain session: a plain check sheds each instance's tables once its check ends.
        const made = new Queries(
          target!,
          undefined,
          new Map<string, string>(),
        ).checked(sessionFor(), looked, undefined);
        console.log(
          typesDump(made.checked, made.loaded.modules, made.loaded.sources),
        );
      }
    } catch (e) {
      if (e instanceof CompileError) console.error(painted(e, target!, src));
      else console.error((e as { message: string }).message);
      process.exit(1);
    }
    process.exit(0);
  }
  const fuzzFlag =
    values.runs !== undefined ||
    values["max-time"] !== undefined ||
    values.corpus !== undefined ||
    values.artifacts !== undefined ||
    values.replay !== undefined ||
    values["no-asan"] === true ||
    values.list === true ||
    values.seed !== undefined ||
    values.seeds !== undefined;
  // A plain build or check goes to a running `fishc daemon`, which builds from what it kept.
  const plainFlags = [
    "out",
    "release",
    "panic",
    "link",
    "debug",
    "leaks",
    "locked",
  ];
  const delegable =
    (command === "build" ||
      (command === "check" && values.out === undefined && !release)) &&
    target !== undefined &&
    (panicName === "unwind" || panicName === "abort") &&
    flags.every((k) => plainFlags.includes(k)) &&
    opt === undefined &&
    overflowChecks === undefined &&
    !verifyContractsFlag &&
    process.env.FISH_BACKEND === undefined;
  if (delegable) {
    const request: DaemonRequest = {
      fishc: compilerDigest(),
      cwd: process.cwd(),
      command: command!,
      file: target!,
      out: out ?? stem(target!),
      release,
      panic: panic,
      links: [...links],
      debug: debugInfo,
      leaks,
      locked,
      colour: colourOn(),
    };
    const reply = await viaDaemon(request);
    if (reply !== undefined) {
      process.stderr.write(reply.stderr);
      if (command === "build" && reply.code === 0)
        for (const w of advisoryWarnings(target!)) console.error(w);
      process.exit(reply.code);
    }
  }
  if (command === "check") {
    const checkAllowed = new Set([
      "panic",
      "json",
      "deny-warnings",
      "portable",
      "locked",
      "offline",
      "timings",
      "timings-functions",
      "timings-json",
      "no-check-cache",
      "check-all",
      "sandbox",
      "allow-cap",
      "backend",
      "flag",
      "comptime-steps",
      "comptime-depth",
      "layout-seed",
      "move-workers",
      "check-workers",
      "runtime-unit",
      "overflow-checks",
      "verify-contracts",
      "effects",
      "trace-comptime",
      "trace-format",
      "trace-filter",
      "error-format",
      "all-errors",
      "explain-errors",
      "hot-patch",
    ]);
    if (
      target === undefined ||
      positionals.length > 2 ||
      flags.some((k) => !checkAllowed.has(k))
    )
      fail(usageOf("check"));
  }
  if (
    command === "check" &&
    target !== undefined &&
    values.out === undefined &&
    !release &&
    !llvm &&
    profile === false &&
    !fuzzFlag &&
    lib === undefined
  ) {
    try {
      const start = performance.now();
      // Nothing but the warnings is read once the check ends, so it keeps what a plain build keeps.
      const emitEffects = values.effects === true;
      const made = await checkedFileAsync(
        plain(sessionFor()),
        target,
        emitEffects,
        asJson,
      );
      reportTimings(made.session, FRONT_END, start);
      if (emitEffects && made.effectsReport !== undefined) {
        console.log(made.effectsReport!);
        if (!asJson || deny) reportWarnings(made.warnings, target, false, deny);
      } else {
        reportWarnings(made.warnings, target, asJson, deny);
      }
      if (values.portable === true && !portableReported(target))
        process.exit(1);
    } catch (e) {
      if (e instanceof CompileError && asJson)
        console.log(
          diagnosticsJson([e], "error", target, readFileSync(target, "utf8")),
        );
      else if (e instanceof CompileError)
        console.error(painted(e, target, readFileSync(target, "utf8")));
      else console.error((e as { message: string }).message);
      process.exit(1);
    }
    process.exit(0);
  }
  if (command === "run") {
    const runAllowed = new Set([
      "interpret",
      "panic",
      "release",
      "link",
      "linker",
      "debug",
      "leaks",
      "profile",
      "heap-profile",
      "trace-runtime",
      "locked",
      "offline",
      "timings",
      "timings-functions",
      "timings-json",
      "no-check-cache",
      "check-all",
      "sandbox",
      "allow-cap",
      "backend",
      "flag",
      "comptime-steps",
      "comptime-depth",
      "layout-seed",
      "move-workers",
      "runtime-unit",
      "overflow-checks",
      "verify-contracts",
      "trace-comptime",
      "trace-format",
      "trace-filter",
      "error-format",
      "all-errors",
      "explain-errors",
      "hot-patch",
    ]);
    if (
      target === undefined ||
      flags.some((k) => !runAllowed.has(k)) ||
      (panicName !== "unwind" && panicName !== "abort")
    )
      fail(usageOf("run"));
  }
  if (
    command === "run" &&
    target !== undefined &&
    values.out === undefined &&
    !llvm &&
    !fuzzFlag &&
    lib === undefined
  ) {
    if (values.interpret === true) {
      let handled = false;
      let interpretCode: i64 = 1;
      try {
        const res = runInterpreted(sessionFor(), target, programArgs);
        handled = res.ran;
        interpretCode = res.code;
      } catch (e) {
        if (e instanceof CompileError)
          console.error(painted(e, target, readFileSync(target, "utf8")));
        else console.error((e as { message: string }).message);
        process.exit(1);
      }
      if (handled) process.exit(interpretCode);
    }
    // A lone file's program is built where nothing else looks, and removed once it has run.
    const scratch = out === undefined ? scratchDir("fishc-run-") : undefined;
    const binary = out ?? join(scratch!, stem(target));
    let code = 1;
    try {
      const start = performance.now();
      let looked: string[] = [];
      const made = built(
        sessionFor(),
        target,
        binary,
        release,
        panic,
        [...links],
        linking({ ...hostTarget(), package: dirname(resolve(target)) }),
        leaks,
        debugInfo,
        looked,
        profile,
      );
      reportTimings(
        made.session,
        [...FRONT_END, "codegen", "instrument", "split", ...NATIVE_STAGES],
        start,
      );
      for (const w of made.warnings)
        console.error(
          painted(w, target, readFileSync(target, "utf8"), "warning"),
        );
      code = ranProgram(binary, programArgs);
    } catch (e) {
      if (e instanceof CompileError)
        console.error(painted(e, target, readFileSync(target, "utf8")));
      else console.error((e as { message: string }).message);
    } finally {
      if (scratch !== undefined)
        rmSync(scratch, { recursive: true, force: true });
    }
    process.exit(code);
  }
  if (command === "debug" && target !== undefined) {
    if (
      values.out !== undefined ||
      flags.some(
        (k) =>
          k !== "panic" &&
          k !== "debug" &&
          k !== "release" &&
          k !== "offline" &&
          k !== "locked",
      )
    )
      fail(usageOf("debug"));
    const lldb =
      which("lldb") ??
      fail(
        "fishc debug: no lldb on PATH; install LLVM's lldb, or on macOS the Xcode command line tools",
      );
    // The display rules, and a lone file's binary, go in a scratch directory removed once lldb exits.
    const scratch = scratchDir("fishc-debug-");
    const binary = out ?? join(scratch, basename(target, ".fsh"));
    const rules = join(scratch, "fish_lldb.py");
    let code = 1;
    try {
      writeFileSync(rules, LLDB_RULES);
      let looked: string[] = [];
      const made = built(
        sessionFor(),
        target,
        binary,
        release,
        panic,
        [...links],
        linking({ ...hostTarget(), package: dirname(resolve(target)) }),
        false,
        true,
        looked,
      );
      for (const w of made.warnings)
        console.error(
          painted(w, target, readFileSync(target, "utf8"), "warning"),
        );
      code = ranProgram(lldb, [
        "-o",
        `command script import ${JSON.stringify(rules)}`,
        "--",
        binary,
        ...programArgs,
      ]);
    } catch (e) {
      if (e instanceof CompileError)
        console.error(painted(e, target, readFileSync(target, "utf8")));
      else console.error((e as { message: string }).message);
    } finally {
      rmSync(scratch, { recursive: true, force: true });
    }
    process.exit(code);
  }
  if (
    command === "watch" &&
    values.check === true &&
    target !== undefined &&
    values.out === undefined &&
    !llvm &&
    lib === undefined
  ) {
    if (
      release ||
      values.debug === true ||
      leaks ||
      links.length > 0 ||
      programArgs.length > 0
    )
      fail(
        "fishc watch --check: only checks, building and running nothing, so it takes no '--release', '-g', '--leaks', '--link' or program arguments",
      );
    if (values.panic !== "unwind")
      fail(
        "fishc watch --check: '--panic' applies only to building or running a program",
      );
    const watchCheckAllowed = new Set([
      "check",
      "panic",
      "locked",
      "offline",
      "timings",
      "timings-functions",
      "timings-json",
      "no-check-cache",
      "check-all",
      "sandbox",
      "allow-cap",
      "backend",
      "flag",
      "comptime-steps",
      "comptime-depth",
      "layout-seed",
      "move-workers",
      "runtime-unit",
      "overflow-checks",
      "verify-contracts",
      "error-format",
      "all-errors",
      "explain-errors",
    ]);
    if (flags.some((k) => !watchCheckAllowed.has(k))) fail(usageOf("watch"));
    const watched = await watchCheck(
      sessionFor,
      target,
      findManifest(dirname(resolve(target))),
    );
    process.exit(watched);
  }
  if (command === "watch") {
    const watchAllowed = new Set([
      "panic",
      "release",
      "link",
      "linker",
      "debug",
      "leaks",
      "profile",
      "heap-profile",
      "trace-runtime",
      "locked",
      "offline",
      "timings",
      "timings-functions",
      "timings-json",
      "no-check-cache",
      "check-all",
      "sandbox",
      "allow-cap",
      "backend",
      "flag",
      "comptime-steps",
      "comptime-depth",
      "layout-seed",
      "move-workers",
      "runtime-unit",
      "overflow-checks",
      "verify-contracts",
      "clear",
      "debounce",
      "watch-path",
      "verify",
      "error-format",
      "all-errors",
      "explain-errors",
    ]);
    if (
      target === undefined ||
      flags.some((k) => !watchAllowed.has(k)) ||
      (panicName !== "unwind" && panicName !== "abort")
    )
      fail(usageOf("watch"));
  }
  if (
    command === "watch" &&
    target !== undefined &&
    values.out === undefined &&
    !llvm &&
    !fuzzFlag &&
    lib === undefined
  ) {
    const entry = target;
    const scratch = scratchDir("fishc-watch-");
    const binary = out ?? join(scratch, stem(entry));
    const hotPatch =
      !release &&
      !(values.verify === true || process.env.FISH_WATCH_VERIFY !== undefined) &&
      process.platform !== "win32";
    const hotPatchFile = hotPatch ? join(scratch, "hotpatch.ctl") : undefined;
    // What each build takes, the callback's own, since it may run on another thread.
    const manifest = findManifest(dirname(resolve(entry)));
    const rebuild: Rebuild = {
      entry: `${entry}`,
      binary: `${binary}`,
      links: [...links],
      release,
      panic,
      leaks,
      profile,
      debug: debugInfo,
      locked,
      timed,
      verify:
        values.verify === true || process.env.FISH_WATCH_VERIFY !== undefined,
      manifest,
      flags: flagsCopy(buildFlags),
      hotPatch,
      patchDir: hotPatch ? `${scratch}` : undefined,
    };
    const patchRebuild: Rebuild = {
      entry: `${entry}`,
      binary: `${binary}`,
      links: [...links],
      release,
      panic,
      leaks,
      profile,
      debug: debugInfo,
      locked,
      timed,
      verify:
        values.verify === true || process.env.FISH_WATCH_VERIFY !== undefined,
      manifest,
      flags: flagsCopy(buildFlags),
      hotPatch,
      patchDir: hotPatch ? `${scratch}` : undefined,
    };
    await watchProgram({
      entry,
      binary,
      args: programArgs,
      manifest,
      extra,
      settle:
        debounce === undefined ? SETTLE_MS : ((Number(debounce) ?? 0) as i64),
      clear: values.clear === true,
      hotPatchFile,
      build: (kept) => rebuilt(rebuild, kept),
      patch: hotPatch
        ? (kept: Kept | undefined) => patched(patchRebuild, kept)
        : undefined,
      done: () => {
        try {
          rmSync(scratch, { recursive: true, force: true });
        } catch (_e) {
          // The scratch directory is the system's temporary one, which it clears in time.
        }
      },
    });
  }
  if (command === "dev") {
    if (
      target === undefined ||
      positionals.length > 2 ||
      flags.some((k) => k !== "panic" && k !== "locked") ||
      values.panic !== "unwind"
    )
      fail(usageOf("dev"));
    const entry = target!;
    const scratch = scratchDir("fishc-dev-");
    const hostFile = join(scratch, "host.fsh");
    writeFileSync(hostFile, hostSource(join(scratch, "current")));
    // What each callback takes, its own copy, since a closure owns what it captures.
    const forHost: DevBuild = {
      file: hostFile,
      out: join(scratch, "host"),
      locked,
    };
    const forHandlers: DevBuild = { file: `${entry}`, out: "", locked };
    const removing = `${scratch}`;
    await develop({
      entry,
      dir: scratch,
      manifest: findManifest(dirname(resolve(entry))),
      host: () => devHost(forHost),
      handlers: (out) => devHandlers(forHandlers, out),
      done: () => {
        try {
          rmSync(removing, { recursive: true, force: true });
        } catch (_e) {
          // The scratch directory is the system's temporary one, which it clears in time.
        }
      },
    });
  }
  if (command === "build") {
    const prebuiltCheckPaths: string[] =
      values.prebuilt === undefined ? [] : [...values.prebuilt];
    const prebuiltErr = validatePrebuiltBuildFlags(
      libName,
      prebuiltCheckPaths,
      values.target,
      values.app !== undefined,
      values.mobile !== undefined,
      values.python === true,
      values["pg-extension"] === true,
      values.npm === true,
      values.addon === true,
    );
    if (prebuiltErr !== undefined) fail(prebuiltErr!);
  }
  if (command === "build" && values.app !== undefined) {
    let entryFile = file;
    let appManifest: Manifest | undefined = undefined;
    if (entryFile === undefined) {
      const found = findManifest(process.cwd());
      if (found !== undefined) {
        try {
          const m = loadManifest(found!);
          const candidate = join(m.dir, m.entry);
          if (existsSync(candidate)) entryFile = candidate;
          appManifest = m;
        } catch (e) {
          fail((e as { message: string }).message);
        }
      }
    } else {
      const found = findManifest(dirname(resolve(entryFile!)));
      if (found !== undefined) {
        try {
          appManifest = loadManifest(found!);
        } catch (e) {
          fail((e as { message: string }).message);
        }
      }
    }
    if (
      values.app !== "" ||
      entryFile === undefined ||
      values.mobile !== undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.prebuilt !== undefined ||
      allocator !== undefined ||
      values.linker !== undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      cpu !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    process.exit(
      buildDesktopApp(
        sessionFor(),
        entryFile!,
        appManifest,
        values.out,
        release,
        debugInfo,
      ),
    );
  }
  if (command === "build" && values.mobile !== undefined) {
    const platform = values.mobile!;
    if (
      file === undefined ||
      (platform !== "ios" &&
        platform !== "android" &&
        platform !== "react-native") ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.prebuilt !== undefined ||
      allocator !== undefined ||
      values.linker !== undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      cpu !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0 ||
      (values.sysroot !== undefined && platform !== "android")
    )
      fail(usageOf("build"));
    process.exit(
      buildMobile(
        sessionFor,
        file!,
        platform,
        values.out,
        release,
        debugInfo,
        values.sysroot,
      ),
    );
  }
  if (command === "build" && values.python === true) {
    if (
      file === undefined ||
      values.addon === true ||
      values.npm === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.prebuilt !== undefined ||
      allocator !== undefined ||
      values.linker !== undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    process.exit(
      buildPython(sessionFor(), file!, values.out, release, debugInfo),
    );
  }
  if (command === "build" && values["pg-extension"] === true) {
    if (
      file === undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["wasm-ui"] === true ||
      values.islands === true ||
      values.prebuilt !== undefined ||
      allocator !== undefined ||
      values.linker !== undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    process.exit(
      buildPgExtension(sessionFor(), file!, values.out, release, debugInfo),
    );
  }
  if (command === "build" && values["wasm-ui"] === true) {
    if (
      file === undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values.islands === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.prebuilt !== undefined ||
      allocator !== undefined ||
      values.linker !== undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      cpu !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    const fromEnv = process.env.FISH_SYSROOT ?? "";
    process.exit(
      buildWasmUi(
        sessionFor(),
        file!,
        values.out,
        release,
        size,
        debugInfo,
        values.sysroot ?? (fromEnv !== "" ? fromEnv : undefined),
      ),
    );
  }
  if (command === "build" && values.islands === true) {
    if (
      file === undefined ||
      values.addon === true ||
      values.npm === true ||
      values.python === true ||
      values["pg-extension"] === true ||
      values["wasm-ui"] === true ||
      values.mobile !== undefined ||
      values.app !== undefined ||
      values.prebuilt !== undefined ||
      allocator !== undefined ||
      values.linker !== undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      cpu !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    process.exit(buildIslands(sessionFor(), file!, values.out, release));
  }
  if (
    values.cache === true &&
    (command !== "build" ||
      values.addon !== true ||
      values.out !== undefined ||
      values.debug === true)
  )
    fail(usageOf("build"));
  if (
    (values["npm-name"] !== undefined ||
      values["npm-version"] !== undefined ||
      values["npm-platform-pkg"] === true) &&
    (command !== "build" || values.npm !== true)
  )
    fail(usageOf("build"));
  if (command === "build" && values.npm === true) {
    let entryFile = file;
    if (entryFile === undefined) {
      const found = findManifest(process.cwd());
      if (found !== undefined) {
        try {
          const m = loadManifest(found!);
          const candidate = join(m.dir, m.lib);
          if (existsSync(candidate)) entryFile = candidate;
        } catch (e) {
          fail((e as { message: string }).message);
        }
      }
    }
    if (
      entryFile === undefined ||
      values.addon === true ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      cpu !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    process.exit(
      buildNpm(
        sessionFor(),
        entryFile!,
        values.out,
        release,
        debugInfo,
        values["npm-name"],
        values["npm-version"],
        values["npm-platform-pkg"] === true,
      ),
    );
  }
  if (command === "build" && values.addon === true) {
    if (
      file === undefined ||
      lib !== undefined ||
      llvm ||
      values.static === true ||
      values.target !== undefined ||
      values.sanitize !== undefined ||
      values["pgo-instrument"] === true ||
      values.pgo !== undefined ||
      values["pgo-from"] !== undefined ||
      cpu !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0
    )
      fail(usageOf("build"));
    process.exit(
      buildAddon(
        sessionFor(),
        file!,
        values.out,
        release,
        // The cache keeps an addon by build mode alone, so a cached one is built without debug info.
        debugInfo && values.cache !== true,
        values.cache === true,
      ),
    );
  }
  if (
    command !== "build" ||
    target === undefined ||
    values.fix === true ||
    values.rank === true ||
    values.files === true ||
    values["fail-on-worse"] === true ||
    values.self !== undefined ||
    values.plan !== undefined ||
    values.compare !== undefined ||
    values.time === true ||
    fuzzFlag ||
    (panicName !== "unwind" && panicName !== "abort") ||
    links.some((l) => l.trim() === "") ||
    (libName !== undefined &&
      libName !== "static" &&
      libName !== "shared" &&
      libName !== "prebuilt" &&
      libName !== "prebuilt-shared")
  ) {
    if (command !== undefined && command!.endsWith(".fsh"))
      fail(`fishc: can't find '${command!}'`);
    if (command !== undefined && commandNamed(command!) === undefined)
      fail(notACommand("fishc:", command!));
    fail(command === undefined ? overview() : usageOf(command!));
  }
  // A library keeps no frames to name sites with, and its host's exit isn't the library's to report.
  if (values.timings === true && lib !== undefined)
    fail(
      "fishc build: '--timings' times an executable's build; leave out '--lib' to time the program it would be built from",
    );
  if (json !== undefined && lib !== undefined)
    fail(
      "fishc build: '--timings-json' times an executable's build; leave out '--lib' to time the program it would be built from",
    );
  if (leaks && lib !== undefined)
    fail(
      "fishc build: '--leaks' can't build a library; build the program that uses it with '--leaks' instead",
    );
  if (values.sim === true && lib !== undefined)
    fail(
      "fishc build: '--sim' can't build a library; build the program that uses it with '--sim' instead",
    );
  if (profile !== false && lib !== undefined) {
    const flag = profilingFlag(profile);
    fail(
      `fishc build: '${flag}' can't build a library; build the program that uses it with '${flag}' instead`,
    );
  }
  if (values.static === true && lib !== undefined)
    fail(
      "fishc build: '--static' builds an executable, not a library; leave out '--lib', or '--static'",
    );
  if ((values.static === true || values.dockerfile === true) && llvm)
    fail(
      "fishc build: '--emit-llvm' prints the IR without linking it, so '--static' and '--dockerfile' don't apply; leave them out",
    );
  const sanitize =
    values.sanitize === undefined
      ? undefined
      : values.sanitize.flatMap((s) => s.split(","));
  if (sanitize !== undefined && lib !== undefined)
    fail(
      "fishc build: '--sanitize' can't build a library; build the program that uses it with '--sanitize' instead",
    );
  if (sanitize !== undefined && llvm)
    fail(
      "fishc build: '--emit-llvm' prints the IR before clang instruments it, so '--sanitize' doesn't apply; leave it out",
    );
  if (sanitize !== undefined && sanitize.includes("memory") && links.length > 0)
    fail(
      `fishc build: ${UNINSTRUMENTED} '--link' libraries; build with '--sanitize address' instead`,
    );
  if (sanitize !== undefined && sanitize.includes("ownership")) {
    if (release)
      fail(
        "fishc build: '--sanitize ownership' adds a debug build's checks to its runtime, so it doesn't go with '--release'; leave one of them out",
      );
    // Its blocks carry a header of their own, as theirs do.
    if (leaks || profile === "heap")
      fail(
        `fishc build: '--sanitize ownership' counts what is left undropped itself, so '${leaks ? "--leaks" : "--heap-profile"}' doesn't go with it; leave one of them out`,
      );
  }
  // An instrumented build is a release build, so its profile matches the release build that uses it.
  const instrumenting = values["pgo-instrument"] === true;
  const none: string[] = [];
  const profiles = values.pgo === undefined ? none : values.pgo.map((p) => p);
  const pgoFrom = values["pgo-from"];
  const pgo = instrumenting
    ? "--pgo-instrument"
    : pgoFrom !== undefined
      ? "--pgo-from"
      : "--pgo";
  if (instrumenting && profiles.length > 0)
    fail(
      "fishc build: '--pgo-instrument' writes the binary a profile is taken from, and '--pgo' builds with one; build with one of them",
    );
  if (pgoFrom !== undefined && (instrumenting || profiles.length > 0))
    fail(
      "fishc build: '--pgo-from' builds with a pprof sample profile, so it doesn't go with '--pgo-instrument' or '--pgo'; build with one of them",
    );
  if (profiles.length > 0 && !release)
    fail("fishc build: '--pgo' optimizes a release build; add '--release'");
  if (pgoFrom !== undefined && !release)
    fail("fishc build: '--pgo-from' optimizes a release build; add '--release'");
  if (
    (instrumenting || profiles.length > 0) &&
    (llvm || lib !== undefined || sanitize !== undefined)
  )
    fail(
      `fishc build: '${pgo}' applies to an executable clang builds, so it doesn't go with '--emit-llvm', '--lib' or '--sanitize'`,
    );
  if (pgoFrom !== undefined && (lib !== undefined || sanitize !== undefined))
    fail(
      "fishc build: '--pgo-from' applies to an executable clang builds, so it doesn't go with '--lib' or '--sanitize'",
    );
  if (size && (llvm || lib !== undefined || sanitize !== undefined))
    fail(
      "fishc build: '--release=size' tunes an executable clang links, so it doesn't go with '--emit-llvm', '--lib' or '--sanitize'",
    );
  if (
    (values.expose !== undefined || values["ca-certs"] === true) &&
    values.dockerfile !== true
  )
    fail(
      "fishc build: '--expose' and '--ca-certs' shape the image '--dockerfile' writes; add '--dockerfile'",
    );
  if (values.dockerfile === true && values.static !== true)
    fail(
      "fishc build: '--dockerfile' writes an image holding only the binary, which needs it built with '--static'",
    );
  if (values.target === "js") {
    if (
      llvm ||
      values.static === true ||
      values.dockerfile === true ||
      sanitize !== undefined ||
      instrumenting ||
      profiles.length > 0 ||
      pgoFrom !== undefined ||
      leaks ||
      profile !== false ||
      links.length > 0 ||
      values.sysroot !== undefined ||
      values.debug === true ||
      values.timings === true
    ) {
      fail(
        "fishc build: a js build is a JavaScript module and its .d.ts, so '--emit-llvm', '--static', '--dockerfile', '--sanitize', '--pgo-instrument', '--pgo', '--leaks', '--profile', '--heap-profile', '--trace-runtime', '--link', '--sysroot', '-g' and '--timings' don't apply; leave them out",
      );
    }
    try {
      reportWarnings(
        buildJs(sessionFor(), target!, out, release, lib !== undefined),
        target!,
        false,
        deny,
      );
    } catch (e) {
      if (e instanceof CompileError)
        console.error(painted(e, target!, readFileSync(target!, "utf8")));
      else console.error((e as { message: string }).message);
      process.exit(1);
    }
    process.exit(0);
  }
  const wasm = values.target !== undefined && isWasm(values.target);
  if (wasm) {
    const what = `fishc build: a ${values.target ?? ""} build is a WebAssembly module`;
    if (lib !== undefined)
      fail(`${what} a WASI runtime starts, not a library; leave out '--lib'`);
    if (values.static === true)
      fail(
        `${what}, which holds everything it links already; leave out '--static'`,
      );
    if (sanitize !== undefined)
      fail(
        `${what}, and clang has no sanitizer runtimes for wasm32; leave out '--sanitize'`,
      );
    if (allocator !== undefined)
      fail(
        `${what}, which uses wasi-libc's allocator; leave out '--allocator'`,
      );
    if (instrumenting || profiles.length > 0 || pgoFrom !== undefined)
      fail(
        `${what}, and clang has no profile runtime for wasm32; leave out '${pgo}'`,
      );
    if (profile === "trace")
      fail(`${what}, which '--trace-runtime' doesn't record yet; leave it out`);
    if (profile !== false)
      fail(
        `${what}, and WASI has no signals to sample or report a profile with; leave out '${profilingFlag(profile)}'`,
      );
    // --panic defaults to unwind, so only one written out is refused.
    if (
      panicName === "unwind" &&
      Bun.argv.some((a) => a === "--panic" || a.startsWith("--panic="))
    )
      fail(
        `${what}, which can't unwind, so a panic in it prints its message and exits with 101; leave out '--panic=unwind'`,
      );
  }
  if (values.target === "wasm32-wasip2") {
    if (
      llvm ||
      leaks ||
      links.length > 0 ||
      values.timings === true ||
      values.sbom === true ||
      asJson
    )
      fail(
        "fishc build: a wasm32-wasip2 build is a component made from the file's exports, which '--emit-llvm', '--leaks', '--link', '--timings', '--sbom' and '--json' don't apply to yet; leave them out",
      );
    const fromEnv = process.env.FISH_SYSROOT ?? "";
    process.exit(
      buildComponent(
        sessionFor(),
        target!,
        out,
        release,
        debugInfo,
        values.sysroot ?? (fromEnv !== "" ? fromEnv : undefined),
      ),
    );
  }
  const bare = values.target !== undefined && isBareMetal(values.target);
  const unikernel = values.target !== undefined && isUnikernel(values.target);
  if (cpu !== undefined && (llvm || values.target === "js" || bare || unikernel))
    fail(
      "fishc build: '--target-cpu' tunes the code clang writes for a CPU, so it doesn't go with '--emit-llvm', a js build or a bare-metal/unikernel target, which names its own CPU",
    );
  if (values.arena !== undefined && !bare && !unikernel)
    fail(
      "fishc build: '--arena' declares a bare-metal or unikernel build's heap; build with '--target thumbv7em-none-eabihf', '--target riscv32imc-unknown-none-elf', or '--target unikernel'",
    );
  const arenaBytes =
    values.arena === undefined
      ? undefined
      : (wholeNumber(values.arena) ??
        fail(
          `fishc build: '--arena' takes the arena's size in bytes, a whole number above 0, not '${values.arena}'`,
        ));
  if (bare || unikernel) {
    const what = `fishc build: a ${values.target ?? ""} build has no OS runtime`;
    if (lib !== undefined)
      fail(
        `${what}; it is an image for the board, not a library, so leave out '--lib'`,
      );
    if (values.static === true || values.dockerfile === true)
      fail(
        `${what} and links everything it holds already; leave out '--static'`,
      );
    if (
      sanitize !== undefined ||
      instrumenting ||
      profiles.length > 0 ||
      pgoFrom !== undefined ||
      profile !== false ||
      leaks
    )
      fail(
        `${what} to report from; leave out '--sanitize', '--pgo', '--profile', '--heap-profile', '--trace-runtime' and '--leaks'`,
      );
    if (links.length > 0)
      fail(`${what} and links no C libraries; leave out '--link'`);
    if (allocator !== undefined)
      fail(`${what} and uses its arena allocator; leave out '--allocator'`);
    if (values.prebuilt !== undefined)
      fail(`${what} and cannot link prebuilt packages; leave out '--prebuilt'`);
    if (Bun.argv.some((a) => a === "--panic" || a.startsWith("--panic=")))
      fail(`${what}, and a panic there halts; leave out '--panic'`);
  }
  if (values.target !== undefined && isWindows(values.target)) {
    const what = `fishc build: a ${values.target} build`;
    if (lib !== undefined)
      fail(
        `${what} is an executable; libraries for Windows aren't built yet, so leave out '--lib'`,
      );
    if (values.static === true)
      fail(
        `${what} links its C runtime and threads into the executable already; leave out '--static'`,
      );
    if (sanitize !== undefined)
      fail(
        `${what} has no sanitizer runtime in llvm-mingw; leave out '--sanitize'`,
      );
    if (profile === "trace")
      fail(`${what} isn't one '--trace-runtime' records yet; leave it out`);
    if (profile !== false)
      fail(
        `${what} has no signals to sample or report a profile with; leave out '${profilingFlag(profile)}'`,
      );
  }
  let samplePgo: SamplePgoInput | undefined = undefined;
  if (pgoFrom !== undefined) {
    if (!existsSync(pgoFrom))
      fail(`fishc build: the pprof profile '${pgoFrom}' doesn't exist`);
    try {
      samplePgo = {
        path: pgoFrom,
        decoded: decodePprof(readFileSync(pgoFrom)),
      };
    } catch (e) {
      fail(
        `fishc build: invalid pprof profile '${pgoFrom}': ${(e as { message: string }).message}`,
      );
    }
  }
  // A module never unwinds: WASI preview 1 has no exceptions to unwind with.
  const panicking: Panic = wasm ? "abort" : panic;
  try {
    if (llvm) {
      if (values.prebuilt !== undefined)
        fail(
          "fishc build: '--emit-llvm' cannot be combined with '--prebuilt'; leave out '--prebuilt'",
        );
      const start = performance.now();
      let looked: string[] = [];
      const made = await compiledInAsync(
        newCompilation(plain(sessionFor())),
        readFileSync(target!, "utf8"),
        target!,
        release,
        panicking,
        lib !== undefined,
        leaks,
        debugInfo,
        looked,
        profile,
        false,
        false,
        sanitize !== undefined && sanitize.includes("ownership"),
        samplePgo !== undefined,
        values["fn-reach"] === true,
      );
      reportTimings(
        made.checked.tables.session,
        [...FRONT_END, "codegen"],
        start,
      );
      // The IR is written only when the build passes, and a plain one has never printed its warnings.
      if (deny) reportWarnings(made.checked.warnings, target!, false, true);
      if (samplePgo !== undefined) {
        const rewritten = rewriteIrForSamplePgo(made.ir.join("\n"));
        const sampleRes = buildSampleProfile(
          samplePgo.decoded,
          rewritten.functions,
        );
        console.error(formatSampleCoverage(sampleRes, samplePgo.path));
        writePieces([rewritten.ir]);
      } else {
        writePieces(
          release && !debugInfo
            ? [foldIdenticalFunctions(made.ir.join("\n")).ir]
            : made.ir,
        );
      }
      if (tracing) printTrace(traceFormat);
    } else {
      // FISH_SYSROOT is for building for another target, never the host's own plain builds.
      const fromEnv = process.env.FISH_SYSROOT ?? "";
      const sysroot =
        values.sysroot ??
        (values.target !== undefined &&
        values.target !== hostTriple() &&
        fromEnv !== ""
          ? fromEnv
          : undefined);
      const resolved = resolveTarget(values.target, sysroot);
      const base = values.static === true ? staticTarget(resolved) : resolved;
      const sanitized = sanitize !== undefined;
      const tuned = cpu !== undefined ? cpuTarget(base, cpu!) : base;
      const sanitizing =
        sanitize !== undefined
          ? sanitizedTarget(tuned, sanitize)
          : size
            ? sizeTarget(tuned)
            : tuned;
      const placed: Target = {
        ...sanitizing,
        package: dirname(resolve(target!)),
        opt,
        lto: ltoMode === "thin" ? "thin" : undefined,
      };
      let platform = linking(
        instrumenting
          ? withFlags(placed, [...PGO_INSTRUMENT])
          : profiles.length > 0
            ? withFlags(placed, pgoUse(profiles))
            : placed,
      );
      platform.allocator = allocator;
      // A sanitizer's report names .fsh lines only when the program carries line tables.
      const debug = debugInfo || sanitized;
      const lambda = isLambda(platform.triple);
      const named =
        out ??
        `${stem(target!)}${wasm ? (values.target === "browser" || values.target === "edge" ? ".js" : ".wasm") : isWindows(platform.triple) ? ".exe" : lambda ? ".zip" : ""}`;
      const page =
        values.target === "browser" || values.target === "edge"
          ? browserFiles(named)
          : undefined;
      // A Lambda function's executable is built as bootstrap, then zipped where the build was asked to write.
      const scratch = lambda ? scratchDir("fishc-lambda-") : undefined;
      const binary =
        page !== undefined
          ? page.module
          : scratch !== undefined
            ? join(scratch, "bootstrap")
            : named;
      const ports: string[] =
        values.expose === undefined ? [] : [...values.expose];
      let container: Container = {
        expose: ports,
        certs: values["ca-certs"] === true,
      };
      const image =
        values.dockerfile === true
          ? dockerfilePath(binary, container)
          : undefined;
      const signingKeyPath = signingRequested
        ? values.sign !== ""
          ? values.sign!
          : (values["sign-key"] ??
            process.env.FISH_SIGNING_KEY ??
            process.env.FISH_SIGN_KEY ??
            "")
        : undefined;
      if (
        signingRequested &&
        (signingKeyPath === undefined || signingKeyPath === "")
      )
        fail(
          "fishc build: '--sign' needs an Ed25519 private key path, or FISH_SIGNING_KEY set in the environment",
        );
      const signingKey =
        signingKeyPath !== undefined
          ? loadSigningKey(signingKeyPath)
          : undefined;
      const attestKeyPath = attestRequested
        ? (values["sign-key"] ??
          (values.sign !== undefined && values.sign !== ""
            ? values.sign!
            : undefined) ??
          process.env.FISH_SIGN_KEY ??
          process.env.FISH_SIGNING_KEY ??
          "")
        : undefined;
      if (
        attestRequested &&
        (attestKeyPath === undefined || attestKeyPath === "")
      )
        fail(
          "fishc build: '--attest' needs an Ed25519 private key via '--sign-key <path>', FISH_SIGN_KEY, or FISH_SIGNING_KEY",
        );
      const attestKey =
        attestKeyPath !== undefined ? loadSigningKey(attestKeyPath) : undefined;
      try {
        let warnings: CompileError[];
        let npm: NpmPart[] = [];
        if (libName === "prebuilt" || libName === "prebuilt-shared") {
          const prebuiltKind: AbiLinkKind =
            libName === "prebuilt-shared" ? "shared" : "static";
          warnings = buildPrebuiltPackage(
            sessionFor(),
            target!,
            binary,
            prebuiltKind,
            release,
            panic,
            [...links],
            copyTarget(platform),
            debug,
          ).warnings;
        } else if (lib !== undefined)
          warnings = buildLibrary(
            sessionFor(),
            target!,
            binary,
            lib,
            release,
            panic,
            [...links],
            copyTarget(platform),
            debug,
          ).warnings;
        else if (bare)
          warnings = buildBareMetal(
            sessionFor(),
            target!,
            binary,
            release,
            copyTarget(platform),
            arenaBytes,
            debug,
          );
        else if (unikernel)
          warnings = buildUnikernel(
            sessionFor(),
            target!,
            binary,
            release,
            copyTarget(platform),
            arenaBytes,
            debug,
          );
        else {
          const prebuiltPaths: string[] =
            values.prebuilt === undefined ? [] : [...values.prebuilt];
          let prebuiltObjects: string[] = [];
          for (const manifestPath of prebuiltPaths) {
            const checkedAbi = validateAbiPackage(
              manifestPath,
              resolvedAbiTriple(platform),
            );
            if (checkedAbi.ok === false) {
              fail(`fishc build: ${checkedAbi.code}: ${checkedAbi.message}`);
            }
            prebuiltObjects.push(checkedAbi.libraryPath);
            if (checkedAbi.manifest.linkKind === "shared") {
              platform.link.push("-Xlinker");
              platform.link.push("-rpath");
              platform.link.push("-Xlinker");
              platform.link.push(dirname(resolve(checkedAbi.libraryPath)));
            }
          }
          const start = performance.now();
          let looked: string[] = [];
          let session = sessionFor();
          if (platform.cc !== undefined) session.cc = platform.cc;
          const made = built(
            session,
            target!,
            binary,
            release || instrumenting,
            panicking,
            [...links],
            copyTarget(platform),
            leaks,
            debug,
            looked,
            profile,
            values["hot-patch"] === true,
            values.sim === true,
            samplePgo,
            values["fn-reach"] === true,
            values["emit-unit-manifest"],
            prebuiltObjects,
          );
          reportTimings(
            made.session,
            [...FRONT_END, "codegen", "instrument", "split", ...NATIVE_STAGES],
            start,
          );
          warnings = made.warnings;
          npm = made.npm;
          if (made.tls) container.certs = true;
        }
        if (page !== undefined)
          writeFileSync(
            page.loader,
            loader(basename(page.module), values.target === "edge"),
          );
        if (scratch !== undefined) {
          writeFileSync(named, zipped("bootstrap", readFileSync(binary)));
          rmSync(scratch, { recursive: true, force: true });
        }
        if (image !== undefined)
          writeFileSync(image, dockerfile(binary, container));
        if (values.sbom === true)
          writeFileSync(
            `${named}.cdx.json`,
            `${indented(sbomOf(target!, process.env.SOURCE_DATE_EPOCH, npm))}\n`,
          );
        if (signingKey !== undefined)
          signBinaryFile(named, signingKey, signOut);
        if (attestKey !== undefined) {
          let provCompilation = newCompilation(sessionFor());
          const provLoaded = load(provCompilation, target!);
          const stmt = buildProvenanceStatement(
            named,
            target!,
            provLoaded,
            process.env.SOURCE_DATE_EPOCH,
            npm,
          );
          const env = signStatement(stmt, attestKey);
          const attestOut =
            values.attest !== undefined && values.attest !== ""
              ? values.attest!
              : `${named}.provenance.json`;
          writeProvenance(env, attestOut);
        }
        reportWarnings(warnings, target!, asJson, deny, [
          ...advisoryWarnings(target!),
          ...npmAdvisoryWarnings(npm),
        ]);
        if (tracing) printTrace(traceFormat);
      } catch (e) {
        // A missing header or library for another target is most often a missing or partial sysroot.
        if (
          e instanceof Error &&
          platform.compile.includes("-target") &&
          e.message.startsWith("clang failed")
        )
          throw new Error(
            `${e.message}\nfishc build: building for ${platform.triple} needs its headers and libraries; check that --sysroot or FISH_SYSROOT names a complete sysroot for it`,
          );
        throw e;
      }
    }
  } catch (e) {
    if (e instanceof CompileError && asJson)
      console.log(
        diagnosticsJson([e], "error", target!, readFileSync(target!, "utf8")),
      );
    else if (e instanceof CompileError)
      console.error(painted(e, target!, readFileSync(target!, "utf8")));
    else console.error((e as { message: string }).message);
    // What ran before comptime code failed is what a trace is for.
    if (tracing) printTrace(traceFormat);
    process.exit(1);
  }
}

// The profile the package around the working directory sets for a release build or a dev one; none
// when there is no package or its manifest doesn't read, which building it then reports.
function packageProfile(release: boolean): BuildProfile | undefined {
  const found = findManifest(process.cwd());
  if (found === undefined) return undefined;
  try {
    const manifest = readManifest(
      readFileSync(found!, "utf8"),
      dirname(found!),
    );
    return release ? manifest.releaseProfile : manifest.devProfile;
  } catch (_e) {
    return undefined;
  }
}

// The comptime trace: a tree on stderr, or one JSON document on stdout.
function printTrace(format: string): void {
  if (format === "json") process.stdout.write(`${traceJson()}\n`);
  else process.stderr.write(traceTree());
}

// A build's or a check's warnings on stderr, or as JSON on stdout, then `notes`, a build's
// advisories' lines, on stderr. With `--deny-warnings` each warning is shown as an error and any
// one fails the build, for CI; what the build wrote is left in place.
function reportWarnings(
  warnings: Ref<CompileError[]>,
  file: string,
  asJson: boolean,
  deny: boolean,
  notes: string[] = [],
): void throws IoError {
  const src = readFileSync(file, "utf8");
  const kind = deny ? "error" : "warning";
  if (asJson) console.log(diagnosticsJson(warnings, kind, file, src));
  else for (const w of warnings) console.error(painted(w, file, src, kind));
  for (const n of notes) console.error(n);
  if (!deny || warnings.length === 0) return;
  if (!asJson)
    console.error(
      `fishc build: ${warnings.length} warning${warnings.length === 1 ? "" : "s"} denied by '--deny-warnings'`,
    );
  process.exit(1);
}

if (import.meta.main) main();
