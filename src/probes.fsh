// `@probe` declarations lowered to USDT tracepoints in the IR alone, with no dtrace tool or
// sys/sdt.h at build time: macOS's linker turns calls of the DTrace ABI's symbols into a DOF
// section and patches them to `nop`, and Linux tracers read a `.note.stapsdt` note per call site.
import { type Type } from "./typing.fsh";

// Every probe is the `fish` provider's: dtrace scopes probes by process and bpftrace by binary.
const PROVIDER = "fish";

export type ProbeKind = "dtrace" | "stapsdt";

// How the build's target is traced, its triple empty for the host: none on Windows, wasm or bare
// metal, where the call is dropped once its arguments are evaluated.
export function probeKind(
  triple: string,
  platform: string,
): ProbeKind | undefined {
  if (triple === "" ? platform === "darwin" : triple.endsWith("-apple-darwin"))
    return "dtrace";
  if (triple === "" ? platform === "linux" : triple.includes("-linux-"))
    return "stapsdt";
  return undefined;
}

// What DTrace's argument types are spelled as, hex-encoded into the probe's symbol.
function dtraceType(t: Type): string {
  return t === "string" ? "char *" : "long";
}

function hex(text: string): string {
  let out = "";
  for (const b of new TextEncoder().encode(text))
    out += b.toString(16).padStart(2, "0");
  return out;
}

// The symbols `dtrace -h` would declare for the probe: the call ld64 makes a probe site of, and
// its is-enabled test.
export function dtraceSymbols(
  name: string,
  params: Ref<Type[]>,
): { probe: string; enabled: string } {
  let types = "";
  for (const t of params) types += `$${hex(dtraceType(t))}`;
  return {
    probe: `@"__dtrace_probe$${PROVIDER}$${name}$v1${types}"`,
    enabled: `@"__dtrace_isenabled$${PROVIDER}$${name}$v1"`,
  };
}

// ld64 refuses a provider without its typedefs and stability entries, which `dtrace -h` makes
// each probe site refer to.
export const DTRACE_REFERENCES = [
  `call void asm sideeffect ".reference ___dtrace_typedefs$$${PROVIDER}$$v2", ""()`,
  `call void asm sideeffect ".reference ___dtrace_stability$$${PROVIDER}$$v1$$1_1_0_1_1_0_1_1_0_1_1_0_1_1_0", ""()`,
];

// A probe's semaphore, which bpftrace raises while it is attached, so the program builds string
// arguments only then. Hidden rather than internal, so a call site in another unit links to it.
export function semaphore(name: string): string {
  return `${PROVIDER}_${name}_semaphore`;
}

export function semaphoreGlobal(name: string): string {
  return `@${semaphore(name)} = hidden global i16 0, section ".probes", align 2`;
}

// A call site's note, as sys/sdt.h writes it: a `nop` where the probe is, then the note naming
// it, its semaphore and where each argument is, `-8@` for a signed word and `8@` otherwise. The
// `@` is written `\100` so the IR text holds no `@` that isn't a symbol.
export function stapsdtCall(
  name: string,
  params: Ref<Type[]>,
  signed: Ref<boolean[]>,
  args: Ref<string[]>,
): string {
  let specs: string[] = [];
  for (let i: usize = 0; i < params.length; i++)
    specs.push(`${signed[i]! ? "-" : ""}8\\5C100$${i}`);
  const lines = [
    "990: nop",
    ".pushsection .note.stapsdt,\\22?\\22,\\22note\\22",
    ".balign 4",
    ".4byte 992f-991f, 994f-993f, 3",
    "991: .asciz \\22stapsdt\\22",
    "992: .balign 4",
    "993: .8byte 990b",
    ".8byte _.stapsdt.base",
    `.8byte ${semaphore(name)}`,
    `.asciz \\22${PROVIDER}\\22`,
    `.asciz \\22${name}\\22`,
    `.asciz \\22${specs.join(" ")}\\22`,
    "994: .balign 4",
    ".popsection",
    ".ifndef _.stapsdt.base",
    ".pushsection .stapsdt.base,\\22aG\\22,\\22progbits\\22,.stapsdt.base,comdat",
    ".weak _.stapsdt.base",
    ".hidden _.stapsdt.base",
    "_.stapsdt.base: .space 1",
    ".size _.stapsdt.base, 1",
    ".popsection",
    ".endif",
  ];
  const constraints = args.map(() => "nor").join(",");
  return `call void asm sideeffect "${lines.join("\\0A")}", "${constraints}"(${args.join(", ")})`;
}
