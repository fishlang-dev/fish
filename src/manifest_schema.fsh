// Single source of truth for `fish.toml` sections, keys, and known values.
// Both `src/manifest.fsh` (validation) and `src/lsp_manifest.fsh` (completion and hover)
// read from these tables so neither can list a section, key, or value the other does not know.

export type ManifestValueSpec = {
  value: string;
  doc: string;
  kind: "string" | "bare";
};

export type ManifestKeySpec = {
  name: string;
  doc: string;
  valueType: string;
  values?: ManifestValueSpec[];
};

export type ManifestSectionSpec = {
  name: string;
  doc: string;
  keys: ManifestKeySpec[];
  open?: boolean;
  containerOnly?: boolean;
  lintRules?: boolean;
  entryKind?: "dependency" | "rust-dependency";
};

export const BOOLEAN_VALUES: ManifestValueSpec[] = [
  { value: "true", doc: "Enable this option.", kind: "bare" },
  { value: "false", doc: "Disable this option.", kind: "bare" },
];

export const EDITION_VALUES: ManifestValueSpec[] = [
  {
    value: "native",
    doc: "Default Fish edition with ownership and value semantics.",
    kind: "string",
  },
  {
    value: "rc",
    doc: "Reference-counted edition that holds objects under automatic reference counting.",
    kind: "string",
  },
  {
    value: "ts-compat",
    doc: "Marks TypeScript code not yet migrated to Fish; builds refuse it while `fishc lint` reads it.",
    kind: "string",
  },
];

export const CAPABILITY_VALUES: ManifestValueSpec[] = [
  {
    value: "net",
    doc: "Network access: sockets, HTTP requests, and DNS lookups.",
    kind: "string",
  },
  {
    value: "fs",
    doc: "Filesystem access: reading, writing, and inspecting files and directories.",
    kind: "string",
  },
  {
    value: "ffi",
    doc: "Foreign function interface: calling native C libraries and Rust crates.",
    kind: "string",
  },
  {
    value: "unsafe",
    doc: "Unsafe blocks and low-level memory operations.",
    kind: "string",
  },
  {
    value: "spawn",
    doc: "Spawning external child processes.",
    kind: "string",
  },
];

export const PROFILE_OPT_VALUES: ManifestValueSpec[] = [
  { value: "0", doc: "No optimization; fastest compile time.", kind: "bare" },
  { value: "1", doc: "Basic optimizations.", kind: "bare" },
  { value: "2", doc: "Standard release optimizations.", kind: "bare" },
  {
    value: "3",
    doc: "Aggressive optimizations for maximum runtime speed.",
    kind: "bare",
  },
  { value: "s", doc: "Optimize for smaller binary size.", kind: "string" },
  {
    value: "z",
    doc: "Optimize aggressively for minimum binary size.",
    kind: "string",
  },
];

export const PROFILE_PANIC_VALUES: ManifestValueSpec[] = [
  {
    value: "unwind",
    doc: "Unwind the stack on panic, running drop handlers.",
    kind: "string",
  },
  {
    value: "abort",
    doc: "Abort the process immediately on panic for smaller binaries.",
    kind: "string",
  },
];

export const PREBUILT_KIND_VALUES: ManifestValueSpec[] = [
  {
    value: "static",
    doc: "Static archive (.a) without embedded runtime objects, linked into the host executable.",
    kind: "string",
  },
  {
    value: "shared",
    doc: "Shared library (.dylib or .so) dynamically resolved against the host runtime.",
    kind: "string",
  },
];

export const DIST_TARGET_VALUES: ManifestValueSpec[] = [
  {
    value: "aarch64-apple-darwin",
    doc: "macOS on Apple Silicon (ARM64).",
    kind: "string",
  },
  {
    value: "x86_64-apple-darwin",
    doc: "macOS on Intel (x86_64).",
    kind: "string",
  },
  {
    value: "aarch64-unknown-linux-musl",
    doc: "Static Linux binary on ARM64 linked with musl.",
    kind: "string",
  },
  {
    value: "x86_64-unknown-linux-musl",
    doc: "Static Linux binary on x86_64 linked with musl.",
    kind: "string",
  },
];

export const LINT_LEVEL_VALUES: ManifestValueSpec[] = [
  {
    value: "off",
    doc: "Disable this lint rule completely (neither reports nor fixes).",
    kind: "string",
  },
  {
    value: "warn",
    doc: "Report violations as warnings without failing `fishc lint`.",
    kind: "string",
  },
  {
    value: "error",
    doc: "Report violations as errors and fail `fishc lint` (default).",
    kind: "string",
  },
];

export const PROFILE_KEY_SPECS: ManifestKeySpec[] = [
  {
    name: "opt",
    doc: "Optimization level (equivalent to `--opt`): `0` to `3`, `\"s\"`, or `\"z\"`.",
    valueType: "string",
    values: PROFILE_OPT_VALUES.clone(),
  },
  {
    name: "debug",
    doc: "Include debug symbols in compiled binaries (equivalent to `-g`).",
    valueType: "boolean",
    values: BOOLEAN_VALUES.clone(),
  },
  {
    name: "overflow-checks",
    doc: "Check integer arithmetic for overflow (equivalent to `--overflow-checks`).",
    valueType: "boolean",
    values: BOOLEAN_VALUES.clone(),
  },
  {
    name: "panic",
    doc: "Behavior when a panic occurs (equivalent to `--panic`): `\"unwind\"` or `\"abort\"`.",
    valueType: "string",
    values: PROFILE_PANIC_VALUES.clone(),
  },
];

export const DEPENDENCY_KEY_SPECS: ManifestKeySpec[] = [
  {
    name: "version",
    doc: "Semver version range from the package registry, e.g. `\"^1.2.0\"`.",
    valueType: "string",
  },
  {
    name: "path",
    doc: "Relative path to a local Fish package directory.",
    valueType: "string",
  },
  {
    name: "git",
    doc: "Git repository URL for the dependency (must be paired with `rev`).",
    valueType: "string",
  },
  {
    name: "rev",
    doc: "Pinned git commit hash (7 to 40 hex characters) for a `git` dependency.",
    valueType: "string",
  },
  {
    name: "capabilities",
    doc: "Capabilities granted to this dependency beyond pure computation.",
    valueType: "string[]",
    values: CAPABILITY_VALUES.clone(),
  },
  {
    name: "isolated",
    doc: "Set to `true` to enforce strict sandbox isolation on this dependency and its transitive dependencies.",
    valueType: "boolean",
    values: BOOLEAN_VALUES.clone(),
  },
  {
    name: "workspace",
    doc: "Set to `true` to inherit this dependency's source from `[workspace.dependencies]`.",
    valueType: "boolean",
    values: [
      {
        value: "true",
        doc: "Inherit this dependency from `[workspace.dependencies]`.",
        kind: "bare",
      },
    ],
  },
];

export const RUST_DEPENDENCY_KEY_SPECS: ManifestKeySpec[] = [
  {
    name: "version",
    doc: "Crates.io version requirement for the Rust crate.",
    valueType: "string",
  },
  {
    name: "features",
    doc: "List of Cargo feature flags to enable on the Rust crate.",
    valueType: "string[]",
  },
  {
    name: "default-features",
    doc: "Whether to enable the crate's default Cargo features.",
    valueType: "boolean",
    values: BOOLEAN_VALUES.clone(),
  },
  {
    name: "path",
    doc: "Local filesystem path to the Rust crate.",
    valueType: "string",
  },
  {
    name: "git",
    doc: "Git repository URL for the Rust crate.",
    valueType: "string",
  },
  {
    name: "rev",
    doc: "Git commit hash to pin a `git` Rust dependency.",
    valueType: "string",
  },
  {
    name: "tag",
    doc: "Git tag to pin a `git` Rust dependency.",
    valueType: "string",
  },
  {
    name: "branch",
    doc: "Git branch to track for a `git` Rust dependency.",
    valueType: "string",
  },
  {
    name: "package",
    doc: "Actual crate name on crates.io when the dependency key is an alias.",
    valueType: "string",
  },
];

export const MANIFEST_SECTIONS: ManifestSectionSpec[] = [
  {
    name: "",
    doc: "Top-level document table; all manifest keys belong inside a `[section]`.",
    keys: [],
    containerOnly: true,
  },
  {
    name: "package",
    doc: "Core metadata and build entry points for the Fish package.",
    keys: [
      {
        name: "name",
        doc: "Package name: lowercase letters, digits, and `-`, starting with a letter (up to 64 characters).",
        valueType: "string",
      },
      {
        name: "version",
        doc: "Package version in semver format without build metadata, e.g. `\"0.1.0\"`.",
        valueType: "string",
      },
      {
        name: "entry",
        doc: "Executable entry `.fsh` file relative to the package root (defaults to `\"src/main.fsh\"`).",
        valueType: "string",
      },
      {
        name: "lib",
        doc: "Library entry `.fsh` file imported by dependents (defaults to `\"src/lib.fsh\"`).",
        valueType: "string",
      },
      {
        name: "edition",
        doc: "Language edition for files in this package (`\"native\"`, `\"rc\"`, or `\"ts-compat\"`).",
        valueType: "string",
        values: EDITION_VALUES.clone(),
      },
      {
        name: "capabilities",
        doc: "Capabilities this package uses (`\"net\"`, `\"fs\"`, `\"ffi\"`, `\"unsafe\"`, `\"spawn\"`). Dependents must grant these.",
        valueType: "string[]",
        values: CAPABILITY_VALUES.clone(),
      },
      {
        name: "isolated",
        doc: "Set to `true` to enforce strict sandbox isolation on this package.",
        valueType: "boolean",
        values: BOOLEAN_VALUES.clone(),
      },
      {
        name: "include",
        doc: "Relative glob patterns of tracked files to include when running `fishc publish`.",
        valueType: "string[]",
      },
      {
        name: "exclude",
        doc: "Relative glob patterns of tracked files to exclude when running `fishc publish`.",
        valueType: "string[]",
      },
      {
        name: "unstable",
        doc: "Unstable feature names whose `@unstable` APIs this package is allowed to use.",
        valueType: "string[]",
      },
      {
        name: "toolchain",
        doc: "Exact `fishc` release version pinned for building this package, e.g. `\"0.1.5\"`.",
        valueType: "string",
      },
      {
        name: "description",
        doc: "Short one-sentence description of what the package does (required for `fishc publish`).",
        valueType: "string",
      },
      {
        name: "license",
        doc: "SPDX license expression, e.g. `\"MIT\"` or `\"Apache-2.0 OR MIT\"` (required for `fishc publish`).",
        valueType: "string",
      },
      {
        name: "repository",
        doc: "Source repository URL, e.g. `\"https://github.com/owner/name\"`.",
        valueType: "string",
      },
      {
        name: "authors",
        doc: "Package authors, each with an optional email, e.g. `[\"Ada Lovelace <ada@example.com>\"]`.",
        valueType: "string[]",
      },
      {
        name: "links",
        doc: "C library names linked into binaries built from this package (as passed to `--link`).",
        valueType: "string[]",
      },
    ],
  },
  {
    name: "dependencies",
    doc: "Fish packages this package depends on, by registry version range, local path, git commit, or workspace.",
    keys: [],
    open: true,
    entryKind: "dependency",
  },
  {
    name: "dev-dependencies",
    doc: "Fish packages imported only by this package's tests.",
    keys: [],
    open: true,
    entryKind: "dependency",
  },
  {
    name: "overrides",
    doc: "Replace any package in the dependency graph with another registry version, local path, or git commit (root package or workspace only).",
    keys: [],
    open: true,
    entryKind: "dependency",
  },
  {
    name: "rust-dependencies",
    doc: "Rust crates callable via `declare module \"rust:<crate>\"`, specified in Cargo format.",
    keys: [],
    open: true,
    entryKind: "rust-dependency",
  },
  {
    name: "registry",
    doc: "Package registry configuration.",
    keys: [
      {
        name: "url",
        doc: "Base URL of the package registry index.",
        valueType: "string",
      },
    ],
  },
  {
    name: "comptime",
    doc: "Compile-time evaluation permissions.",
    keys: [
      {
        name: "reads",
        doc: "Relative glob patterns of package files that `comptime` code is permitted to read.",
        valueType: "string[]",
      },
    ],
  },
  {
    name: "sql",
    doc: "Compile-time SQL schema checking for `std:query` templates.",
    keys: [
      {
        name: "schema",
        doc: "Path to the `.sql` file of `CREATE TABLE` statements relative to the package root.",
        valueType: "string",
      },
    ],
  },
  {
    name: "fmt",
    doc: "Code formatter (`fishc fmt`) settings.",
    keys: [
      {
        name: "exclude",
        doc: "Relative glob patterns of files skipped by `fishc fmt`.",
        valueType: "string[]",
      },
      {
        name: "width",
        doc: "Target maximum line width in columns (positive integer, e.g. `100`).",
        valueType: "integer",
      },
      {
        name: "sortImports",
        doc: "Whether `fishc fmt` sorts import declarations.",
        valueType: "boolean",
        values: BOOLEAN_VALUES.clone(),
      },
    ],
  },
  {
    name: "lint",
    doc: "Per-rule severity overrides for `fishc lint` (map each rule ID to `\"off\"`, `\"warn\"`, or `\"error\"`).",
    keys: [],
    open: true,
    lintRules: true,
  },
  {
    name: "jsx",
    doc: "JSX styling and class-checking configuration.",
    keys: [
      {
        name: "stylesheet",
        doc: "Path to the CSS stylesheet relative to the package root for JSX class checking and tree-shaking.",
        valueType: "string",
      },
    ],
  },
  {
    name: "i18n",
    doc: "Internationalization catalog configuration for `std:i18n`.",
    keys: [
      {
        name: "source",
        doc: "Path to the source locale messages file relative to the package root.",
        valueType: "string",
      },
    ],
  },
  {
    name: "frontend",
    doc: "Browser bundle entry point served by `router.frontend`.",
    keys: [
      {
        name: "entry",
        doc: "Path to the browser entry file relative to the package root (must be inside a subdirectory).",
        valueType: "string",
      },
    ],
  },
  {
    name: "paths",
    doc: "Import specifier aliases mapped to paths inside the package, similar to TypeScript's `paths`.",
    keys: [],
    open: true,
  },
  {
    name: "workspace",
    doc: "Multi-package workspace configuration.",
    keys: [
      {
        name: "members",
        doc: "List of relative directory paths or globs identifying member packages in the workspace.",
        valueType: "string[]",
      },
    ],
  },
  {
    name: "workspace.dependencies",
    doc: "Shared dependencies inherited by workspace members via `{ workspace = true }`.",
    keys: [],
    open: true,
    entryKind: "dependency",
  },
  {
    name: "profile",
    doc: "Build profile container. Configure `[profile.dev]` or `[profile.release]` rather than setting keys directly under `[profile]`.",
    keys: [],
    containerOnly: true,
  },
  {
    name: "profile.dev",
    doc: "Build profile settings applied to default (non-`--release`) builds.",
    keys: PROFILE_KEY_SPECS.clone(),
  },
  {
    name: "profile.release",
    doc: "Build profile settings applied to `--release` builds.",
    keys: PROFILE_KEY_SPECS.clone(),
  },
  {
    name: "dist",
    doc: "Distribution build settings for `fishc dist`.",
    keys: [
      {
        name: "targets",
        doc: "Target triples that `fishc dist` builds self-contained binaries for.",
        valueType: "string[]",
        values: DIST_TARGET_VALUES.clone(),
      },
    ],
  },
  {
    name: "scripts",
    doc: "Named shell commands executed with `fishc run <name>`.",
    keys: [],
    open: true,
  },
  {
    name: "licenses",
    doc: "Dependency license policy enforced by `fishc licenses`.",
    keys: [
      {
        name: "allow",
        doc: "SPDX license identifiers allowed across dependencies, e.g. `[\"MIT\", \"Apache-2.0\"]`.",
        valueType: "string[]",
      },
      {
        name: "allow-packages",
        doc: "Specific dependency package names exempted from the `allow` license list.",
        valueType: "string[]",
      },
      {
        name: "allowPackages",
        doc: "CamelCase alias for `allow-packages`.",
        valueType: "string[]",
      },
    ],
  },
  {
    name: "app",
    doc: "Desktop webview application settings for `fishc build --app`.",
    keys: [
      {
        name: "title",
        doc: "Window title and display name for the desktop application.",
        valueType: "string",
      },
      {
        name: "identifier",
        doc: "Reverse-DNS bundle identifier, e.g. `\"com.example.myapp\"`.",
        valueType: "string",
      },
      {
        name: "bundle-id",
        doc: "Alias for `identifier`.",
        valueType: "string",
      },
      {
        name: "width",
        doc: "Initial window width in pixels (integer from 100 to 16384, defaults to 1024).",
        valueType: "integer",
      },
      {
        name: "height",
        doc: "Initial window height in pixels (integer from 100 to 16384, defaults to 768).",
        valueType: "integer",
      },
      {
        name: "resizable",
        doc: "Whether the application window can be resized (defaults to `true`).",
        valueType: "boolean",
        values: BOOLEAN_VALUES.clone(),
      },
      {
        name: "icon",
        doc: "Relative path to an application icon file inside the package.",
        valueType: "string",
      },
    ],
  },
  {
    name: "prebuilt",
    doc: "Stable ABI prebuilt package settings for `fishc build --lib=prebuilt`.",
    keys: [
      {
        name: "abi",
        doc: "Target stable ABI version (currently `1`).",
        valueType: "integer",
      },
      {
        name: "kind",
        doc: "Prebuilt library archive format (`\"static\"` or `\"shared\"`).",
        valueType: "string",
        values: PREBUILT_KIND_VALUES.clone(),
      },
    ],
  },
  {
    name: "boundaries",
    doc: "Declared module boundary layers and import reachability rules enforced during `fishc check` and `fishc build`.",
    keys: [
      {
        name: "layers",
        doc: "Table mapping each layer name to package-relative glob patterns selecting the files in that layer.",
        valueType: "table",
      },
      {
        name: "allow",
        doc: "Table mapping each layer name to the list of other layer names it is allowed to reach (directly or transitively).",
        valueType: "table",
      },
      {
        name: "deny",
        doc: "Table mapping each layer name to the list of other layer names it is forbidden from reaching (directly or transitively).",
        valueType: "table",
      },
    ],
  },
];

// Look up a section spec by exact table name (including `""` and `"profile"`).
export function manifestSectionIndex(name: string): i64 {
  for (let i: usize = 0; i < MANIFEST_SECTIONS.length; i++) {
    if (MANIFEST_SECTIONS[i]!.name === name) return i as i64;
  }
  return -1;
}

// Names of the fixed keys accepted by the section at index `idx` in `MANIFEST_SECTIONS`.
export function manifestSectionKeyNames(idx: usize): string[] {
  let out: string[] = [];
  for (const k of MANIFEST_SECTIONS[idx]!.keys) out.push(k.name);
  return out;
}

export function manifestKeyNames(specs: Ref<ManifestKeySpec[]>): string[] {
  let out: string[] = [];
  for (const k of specs) out.push(k.name);
  return out;
}

export function manifestValueNames(specs: Ref<ManifestValueSpec[]>): string[] {
  let out: string[] = [];
  for (const v of specs) out.push(v.value);
  return out;
}
