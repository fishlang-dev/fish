// Build allocator resolution, validation, and conflict guards for scripts/build.fsh.
// Handles --allocator <system|mimalloc>, --allocator=<system|mimalloc>, FISHC_ALLOCATOR,
// and conflicts with --leaks and --sanitize before stage 0 is invoked.

export const BUILD_ALLOCATORS = ["system", "mimalloc"];

export type BuildAllocatorChoice = {
  allocator: string;
  explicit: boolean;
  source: string;
};

export type BuildPlan = {
  flags: string[];
  allocator: string;
  allocatorSource: string;
  allocatorExplicit: boolean;
  useMimalloc: boolean;
  pgoProfile?: string;
  pgoInstrument: boolean;
};

// Parses --pgo <path> or --pgo=<path> from CLI arguments.
export function parsePgoFlag(
  args: Ref<string[]>,
): string | undefined throws Error {
  let found: string | undefined = undefined;
  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--pgo") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("-"))
        throw new Error("--pgo requires a profile path");
      found = args[i + 1]!.clone();
      i++;
    } else if (arg.startsWith("--pgo=")) {
      const value = arg.slice("--pgo=".length as i64);
      if (value === "") throw new Error("--pgo requires a profile path");
      found = value;
    }
  }
  return found;
}

function optionValue(args: Ref<string[]>, flag: string): string | undefined {
  for (let i: usize = 0; i + 1 < args.length; i++)
    if (args[i]! === flag) return args[i + 1]!.clone();
  return undefined;
}

export function validateAllocatorName(
  name: string,
  origin: string,
): string throws Error {
  if (!BUILD_ALLOCATORS.includes(name))
    throw new Error(`${origin} takes system or mimalloc, not '${name}'`);
  return name.clone();
}

// Parses --allocator <name> or --allocator=<name> from CLI arguments.
// Validates every occurrence so an invalid value is never silently ignored.
export function parseAllocatorFlag(
  args: Ref<string[]>,
): string | undefined throws Error {
  let found: string | undefined = undefined;
  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--allocator") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("-"))
        throw new Error("--allocator requires a value: system or mimalloc");
      found = validateAllocatorName(args[i + 1]!, "--allocator");
      i++;
    } else if (arg.startsWith("--allocator=")) {
      const value = arg.slice("--allocator=".length as i64);
      found = validateAllocatorName(value, "--allocator");
    }
  }
  return found;
}

// Resolves which allocator scripts/build.fsh should use.
// Precedence: CLI --allocator flag > FISHC_ALLOCATOR env > mode-aware default.
// Plain release builds default to mimalloc; debug, leak-tracking, and sanitizer builds
// default to the system allocator.
export function resolveBuildAllocator(
  args: Ref<string[]>,
  envAllocator: string | undefined,
): BuildAllocatorChoice throws Error {
  const fromFlag = parseAllocatorFlag(args);
  if (fromFlag !== undefined) {
    return {
      allocator: fromFlag!,
      explicit: true,
      source: "flag",
    };
  }
  if (envAllocator !== undefined && envAllocator! !== "") {
    const validated = validateAllocatorName(envAllocator!, "FISHC_ALLOCATOR");
    return {
      allocator: validated,
      explicit: true,
      source: "env",
    };
  }
  const diagnosticBuild =
    args.includes("--debug") ||
    args.includes("--leaks") ||
    args.includes("--sanitize");
  if (diagnosticBuild) {
    return {
      allocator: "system",
      explicit: false,
      source: "default",
    };
  }
  return {
    allocator: "mimalloc",
    explicit: false,
    source: "default",
  };
}

// Whether `fishc build --help` output advertises --allocator support.
export function helpSupportsAllocator(helpText: string): boolean {
  return helpText.includes("--allocator");
}

// Builds the full stage-0 flag list and allocator decision for scripts/build.fsh.
// Rejects invalid --sanitize values, invalid allocators, and incompatible combinations
// (--leaks or --sanitize with mimalloc). If stage 0 lacks --allocator support, an
// explicit mimalloc request fails while an implicit default falls back to system.
export function resolveBuildPlan(
  args: Ref<string[]>,
  envAllocator: string | undefined,
  stage0SupportsMimalloc: boolean = true,
): BuildPlan throws Error {
  const debug = args.includes("--debug");
  let flags = debug ? ["-g"] : ["--release"];
  const leaks = args.includes("--leaks");
  if (leaks) flags.push("--leaks");
  const hasSanitize = args.includes("--sanitize");
  if (hasSanitize) {
    const kind = optionValue(args, "--sanitize") ?? "";
    if (kind !== "address" && kind !== "thread")
      throw new Error(`--sanitize takes address or thread, not '${kind}'`);
    flags.push("--sanitize");
    flags.push(kind);
  }

  const pgoInstrument = args.includes("--pgo-instrument");
  const pgoProfile = parsePgoFlag(args);
  if (pgoInstrument && pgoProfile !== undefined) {
    throw new Error("--pgo-instrument cannot be combined with --pgo");
  }
  if (pgoProfile !== undefined && debug) {
    throw new Error("--pgo requires a release build and cannot be combined with --debug");
  }
  if (pgoInstrument && debug) {
    throw new Error(
      "--pgo-instrument requires a release build and cannot be combined with --debug",
    );
  }
  if ((pgoInstrument || pgoProfile !== undefined) && hasSanitize) {
    throw new Error("PGO flags cannot be combined with --sanitize");
  }

  const choice = resolveBuildAllocator(args, envAllocator);
  let allocator = choice.allocator.clone();
  let allocatorSource = choice.source.clone();

  if (allocator === "mimalloc" && leaks) {
    throw new Error(
      "--allocator=mimalloc cannot be combined with --leaks; use --allocator=system for leak tracking",
    );
  }
  if (allocator === "mimalloc" && hasSanitize) {
    throw new Error(
      "--allocator=mimalloc cannot be combined with --sanitize; use --allocator=system under a sanitizer",
    );
  }

  let useMimalloc = allocator === "mimalloc";
  if (useMimalloc && !stage0SupportsMimalloc) {
    if (choice.explicit) {
      throw new Error(
        "stage 0 does not support --allocator=mimalloc; omit --allocator or pass --allocator=system",
      );
    }
    allocator = "system";
    allocatorSource = "default (stage 0 fallback)";
    useMimalloc = false;
  }

  if (useMimalloc) {
    flags.push("--allocator=mimalloc");
  }
  if (pgoInstrument) {
    flags.push("--pgo-instrument");
  }
  if (pgoProfile !== undefined) {
    flags.push("--pgo");
    flags.push(pgoProfile!);
  }

  return {
    flags,
    allocator,
    allocatorSource,
    allocatorExplicit: choice.explicit,
    useMimalloc,
    pgoProfile,
    pgoInstrument,
  };
}
