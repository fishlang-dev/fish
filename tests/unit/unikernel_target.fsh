// Unikernel target tests: target parsing, toolchain resolution, linker scripts, pure-Fish
// board library, hardware boot shim, QEMU/Firecracker launch configs, refusal messages, and
// end-to-end freestanding ELF compilation and QEMU boot verification.
import { spawnSync, which } from "std:child_process";
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  DEFAULT_UNIKERNEL_ARENA,
  UNIKERNEL_TARGETS,
  canonicalUnikernelTriple,
  firecrackerConfig,
  isUnikernelTriple,
  qemuCommand,
  unikernelArch,
  unikernelBoardSource,
  unikernelLinkerScript,
  unikernelRefusal,
  unikernelStartupShim,
  unikernelToolchain,
  type UnikernelToolchain,
} from "../../src/unikernel.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

function none(_tool: string): string | null {
  return null;
}

function thrown(run: () => UnikernelToolchain throws Error): string {
  try {
    const _t = run();
    return "";
  } catch (e) {
    return e.message;
  }
}

test("unikernel target triples are recognized and parsed accurately", () => {
  for (const t of UNIKERNEL_TARGETS) {
    assert(isUnikernelTriple(t), `${t} recognized by isUnikernelTriple`);
  }
  assert(!isUnikernelTriple("aarch64-apple-darwin"), "darwin is not unikernel");
  assert(
    !isUnikernelTriple("thumbv7em-none-eabihf"),
    "bare-metal MCU is not unikernel",
  );

  same(
    unikernelArch("aarch64-none-unikernel", "x64"),
    "aarch64",
    "explicit aarch64",
  );
  same(
    unikernelArch("x86_64-none-unikernel", "arm64"),
    "x86_64",
    "explicit x86_64",
  );
  same(unikernelArch("unikernel", "arm64"), "aarch64", "shorthand on arm64");
  same(unikernelArch("unikernel", "x64"), "x86_64", "shorthand on x64");
  same(
    canonicalUnikernelTriple("unikernel", "arm64"),
    "aarch64-none-unikernel",
    "canonical arm64",
  );
  same(
    canonicalUnikernelTriple("unikernel", "x64"),
    "x86_64-none-unikernel",
    "canonical x64",
  );
});

test("unikernel toolchain reports missing clang or lld cleanly", () => {
  const darwin = process.platform === "darwin";
  const noClang = thrown(() =>
    unikernelToolchain("aarch64-none-unikernel", none, (_p) => false),
  );
  assert(
    noClang.includes("needs clang with ELF bare-metal support"),
    `missing clang error: ${noClang}`,
  );
  if (darwin) {
    const noLld = thrown(() =>
      unikernelToolchain("x86_64-none-unikernel", none, (_p) => true),
    );
    assert(
      noLld.includes("links with ld.lld, which isn't on PATH"),
      `missing lld error: ${noLld}`,
    );
  }
});

test("linker scripts place aarch64 and x86_64 unikernel sections properly", () => {
  const arm = unikernelLinkerScript("aarch64-none-unikernel");
  assert(arm.includes("ENTRY(_start)"), "aarch64 entry");
  assert(arm.includes(". = 0x40080000;"), "aarch64 QEMU virt load address");
  assert(arm.includes("KEEP(*(.text.boot))"), "aarch64 boot section");
  assert(arm.includes("__stack_top = .;"), "aarch64 stack top");
  assert(arm.includes("__bss_start = .;"), "aarch64 bss start");

  const x64 = unikernelLinkerScript("x86_64-none-unikernel");
  assert(x64.includes("ENTRY(_start32)"), "x86_64 32-bit PVH entry");
  assert(x64.includes(". = 0x100000;"), "x86_64 1 MiB load address");
  assert(x64.includes("KEEP(*(.note.Xen))"), "x86_64 PVH ELF note");
  assert(x64.includes("KEEP(*(.multiboot2))"), "x86_64 Multiboot2 header");
  assert(x64.includes("note PT_NOTE FLAGS(4);"), "x86_64 PT_NOTE phdr");
  assert(x64.includes(".bss.boot (NOLOAD) : ALIGN(4096)"), "x86_64 boot page tables section");
});

test("board library and hardware shim embed arena size, serial, poweroff and virtio hooks", () => {
  const defaultBoard = unikernelBoardSource();
  assert(
    defaultBoard.startsWith(
      `const FSH_UK_ARENA_BYTES: usize = ${DEFAULT_UNIKERNEL_ARENA};\n`,
    ),
    "default 16 MiB arena",
  );
  assert(defaultBoard.includes("export function uk_alloc"), "bump allocator");
  assert(
    defaultBoard.includes("export function uk_virtio_probe"),
    "virtio-mmio probe",
  );
  assert(
    defaultBoard.includes("export function uk_virtio_find_net"),
    "virtio-net scanner",
  );
  assert(defaultBoard.includes("0x74726976"), "virtio magic constant");

  const customBoard = unikernelBoardSource(65536);
  assert(
    customBoard.startsWith("const FSH_UK_ARENA_BYTES: usize = 65536;\n"),
    "custom arena size",
  );

  const shim = unikernelStartupShim(65536);
  assert(
    shim.startsWith("#define FSH_UK_ARENA_BYTES 65536\n"),
    "shim arena define",
  );
  assert(shim.includes("0x09000000UL"), "PL011 UART address");
  assert(shim.includes("0x84000008ULL"), "PSCI SYSTEM_OFF");
  assert(shim.includes("0x3F8"), "COM1 serial port");
  assert(shim.includes(".long _start32"), "PVH ELF note references _start32");
  assert(shim.includes(".code32") && shim.includes(".code64"), "32-bit to 64-bit trampoline");
  assert(shim.includes("0xE85250D6"), "Multiboot2 magic");
  assert(
    shim.includes("andq $~(1 << 2), %rax") &&
      shim.includes("orq $((1 << 9) | (1 << 10)), %rax"),
    "x86_64 SSE/SSE2 enablement",
  );
  assert(
    shim.includes("if (*p == 'z') { longs = 2; p++; }\n    if (*p == '\\0') break;"),
    "uk_vprintf guards trailing length modifier before NUL",
  );
});

test("QEMU command, Firecracker config, and refusal messages are well-formed", () => {
  const armCmd = qemuCommand("app.elf", "aarch64-none-unikernel", 256, true);
  same(armCmd[0]!, "qemu-system-aarch64", "aarch64 qemu binary");
  assert(armCmd.includes("-M") && armCmd.includes("virt"), "virt machine");
  assert(
    armCmd.includes("virtio-net-device,netdev=net0"),
    "virtio-net device flag",
  );

  const x64Cmd = qemuCommand("app.elf", "x86_64-none-unikernel", 128, false);
  same(x64Cmd[0]!, "qemu-system-x86_64", "x86_64 qemu binary");
  assert(
    x64Cmd.includes("-M") && x64Cmd.includes("microvm"),
    "microvm machine",
  );
  assert(!x64Cmd.includes("virtio-net-device,netdev=net0"), "no net by default");

  const fc = firecrackerConfig(
    "/srv/app.elf",
    "x86_64-none-unikernel",
    128,
    2,
    "tap0",
  );
  assert(fc.includes('"kernel_image_path": "/srv/app.elf"'), "fc kernel path");
  assert(fc.includes('"vcpu_count": 2'), "fc vcpu count");
  assert(fc.includes('"mem_size_mib": 128'), "fc mem size");
  assert(fc.includes('"host_dev_name": "tap0"'), "fc tap interface");

  const refusal = unikernelRefusal("aarch64-none-unikernel", [
    "pthread_create",
    "SSL_new",
    "pthread_create",
    "fsh_rt_fs_read_sync",
  ]);
  assert(
    refusal.includes(
      "aarch64-none-unikernel unikernel build has no OS runtime",
    ),
    "refusal header",
  );
  assert(refusal.includes("OS threads"), "pthread explanation");
  assert(refusal.includes("OpenSSL TLS"), "SSL explanation");
  assert(refusal.includes("host filesystem"), "fs explanation");
});

const SAMPLE_APP = `function fib(n: i64): i64 {
  if (n <= 1) return n;
  return fib(n - 1) + fib(n - 2);
}

function main() {
  let xs: i64[] = [];
  for (let i: i64 = 1; i <= 5; i++) xs.push(i * i);
  console.log("fib", fib(20), xs.length, xs[4]!);
}
`;

function wrote(path: string, text: string): void {
  try {
    writeFileSync(path, text);
  } catch (e) {
    assert(false, `writing ${path}: ${e.message}`);
  }
}

function readElfBytes(path: string): u8[] {
  try {
    return readFileSync(path);
  } catch (e) {
    assert(false, `reading ${path}: ${e.message}`);
    return [];
  }
}

function compileUnikernelElf(
  dir: string,
  triple: string,
  outName: string,
): string {
  let tc: UnikernelToolchain;
  try {
    tc = unikernelToolchain(triple);
  } catch (e) {
    assert(false, `unikernelToolchain(${triple}): ${e.message}`);
    return "";
  }
  const appFsh = join(dir, "app.fsh");
  const boardFsh = join(dir, "board.fsh");
  const startupC = join(dir, "startup.c");
  const linkLd = join(dir, "link.ld");
  const outPath = join(dir, outName);

  wrote(appFsh, SAMPLE_APP);
  const appEmit = fishc(dir, [
    "build",
    "app.fsh",
    "--release",
    "--panic=abort",
    "--emit-llvm",
  ]);
  same(`${appEmit.code} ${appEmit.err}`, "0 ", "emit app LLVM IR");
  const appIr = appEmit.out.replace(
    "@fsh_rt_frames = external thread_local global ptr",
    "@fsh_rt_frames = global ptr null",
  );

  const arenaSize: usize = 256 * 1024;
  wrote(boardFsh, unikernelBoardSource(arenaSize));
  const boardEmit = fishc(dir, [
    "build",
    "board.fsh",
    "--lib",
    "--release",
    "--panic=abort",
    "--emit-llvm",
  ]);
  same(`${boardEmit.code} ${boardEmit.err}`, "0 ", "emit board LLVM IR");
  const boardIrPath = join(dir, "board.ll");
  wrote(
    boardIrPath,
    boardEmit.out.replace(
      "@fsh_rt_frames = external thread_local global ptr",
      "@fsh_rt_frames = global ptr null",
    ),
  );

  wrote(startupC, unikernelStartupShim(arenaSize));
  wrote(linkLd, unikernelLinkerScript(triple));

  const args = [
    ...tc.compile,
    "-x",
    "ir",
    "-",
    boardIrPath,
    "-x",
    "c",
    startupC,
    "-x",
    "none",
    `-Wl,-T,${linkLd}`,
    ...tc.link,
    "-o",
    outPath,
    "-O2",
  ];
  const done = spawnSync(tc.cc, args, { input: appIr });
  if (done.status !== 0) {
    const err = new TextDecoder().decode(done.stderr);
    assert(false, `linking ${triple} unikernel failed:\n${err}`);
  }
  return outPath;
}

function readU32LE(bytes: Ref<u8[]>, off: usize): u32 {
  return (
    (bytes[off]! as u32) |
    ((bytes[off + 1]! as u32) << 8) |
    ((bytes[off + 2]! as u32) << 16) |
    ((bytes[off + 3]! as u32) << 24)
  );
}

// Finds the XEN_ELFNOTE_PHYS32_ENTRY (type 18, name "Xen") descriptor in an ELF binary.
function findPvhEntry(bytes: Ref<u8[]>): u32 {
  if (bytes.length < 20) return 0;
  for (let i: usize = 0; i + 20 <= bytes.length; i += 4) {
    if (
      readU32LE(bytes, i) === 4 &&
      readU32LE(bytes, i + 4) === 4 &&
      readU32LE(bytes, i + 8) === 18 &&
      bytes[i + 12]! === 0x58 &&
      bytes[i + 13]! === 0x65 &&
      bytes[i + 14]! === 0x6e &&
      bytes[i + 15]! === 0
    ) {
      return readU32LE(bytes, i + 16);
    }
  }
  return 0;
}

test(
  "compiles aarch64 and x86_64 ELF unikernel images and boots both on QEMU",
  () => {
    let hasToolchain = true;
    try {
      const _t = unikernelToolchain("aarch64-none-unikernel");
    } catch (_e) {
      hasToolchain = false;
    }
    if (!hasToolchain) {
      skip("freestanding ELF toolchain (LLVM clang + ld.lld) not installed");
    }

    const dir = scratch("fish-unikernel-");
    try {
      // 1. Build aarch64-none-unikernel ELF image and verify ELF64 header (machine 0xB7 = AArch64).
      const armElf = compileUnikernelElf(
        dir,
        "aarch64-none-unikernel",
        "app-arm64.elf",
      );
      const armBytes = readElfBytes(armElf);
      assert(
        armBytes[0]! === 0x7f &&
          armBytes[1]! === 0x45 &&
          armBytes[2]! === 0x4c &&
          armBytes[3]! === 0x46,
        "aarch64 ELF magic",
      );
      assert(armBytes[4]! === 2 && armBytes[5]! === 1, "ELF64 little-endian");
      assert(
        armBytes[16]! === 2 && armBytes[18]! === 0xb7 && armBytes[19]! === 0,
        "AArch64 executable",
      );

      // 2. Build x86_64-none-unikernel ELF image and verify ELF64 header (machine 0x3E = x86-64).
      const x64Elf = compileUnikernelElf(
        dir,
        "x86_64-none-unikernel",
        "app-x64.elf",
      );
      const x64Bytes = readElfBytes(x64Elf);
      assert(
        x64Bytes[0]! === 0x7f &&
          x64Bytes[1]! === 0x45 &&
          x64Bytes[2]! === 0x4c &&
          x64Bytes[3]! === 0x46,
        "x86_64 ELF magic",
      );
      assert(x64Bytes[4]! === 2 && x64Bytes[5]! === 1, "ELF64 little-endian");
      assert(
        x64Bytes[16]! === 2 && x64Bytes[18]! === 0x3e && x64Bytes[19]! === 0,
        "x86_64 executable",
      );
      // Verify ELF e_entry and PVH note point to _start32 (past .note.Xen at 0x100000).
      const x64Entry = readU32LE(x64Bytes, 24);
      const pvhEntry = findPvhEntry(x64Bytes);
      assert(
        x64Entry > 0x100000,
        `x86_64 e_entry (${x64Entry}) must point to _start32 past .note.Xen`,
      );
      assert(
        pvhEntry === x64Entry,
        `PVH note entry (${pvhEntry}) must match ELF e_entry (${x64Entry})`,
      );

      // 3. Boot the aarch64 unikernel image under qemu-system-aarch64 if available on the host.
      const qemuArm = which("qemu-system-aarch64");
      if (qemuArm !== null) {
        const cmd = qemuCommand(armElf, "aarch64-none-unikernel", 128, false);
        const run = spawnSync("sh", [
          "-c",
          `"$@" & q=$!; i=0; while kill -0 $q 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; kill $q 2>/dev/null; wait $q 2>/dev/null; true`,
          "sh",
          qemuArm,
          ...cmd.slice(1),
        ]);
        const output = new TextDecoder().decode(run.stdout);
        same(
          output.trim(),
          "fib 6765 5 25",
          `QEMU aarch64 serial output (status ${run.status ?? -1}, stderr: ${new TextDecoder().decode(run.stderr)})`,
        );
      }

      // 4. Boot the x86_64 unikernel image under qemu-system-x86_64 -M microvm if available.
      const qemuX64 = which("qemu-system-x86_64");
      if (qemuX64 !== null) {
        const cmd = qemuCommand(x64Elf, "x86_64-none-unikernel", 128, false);
        const run = spawnSync("sh", [
          "-c",
          `"$@" & q=$!; i=0; while kill -0 $q 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; kill $q 2>/dev/null; wait $q 2>/dev/null; true`,
          "sh",
          qemuX64,
          ...cmd.slice(1),
        ]);
        const output = new TextDecoder().decode(run.stdout);
        assert(
          output.includes("fib 6765 5 25"),
          `QEMU x86_64 microvm serial output did not contain expected line (got: ${JSON.stringify(output)}, status ${run.status ?? -1})`,
        );
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
