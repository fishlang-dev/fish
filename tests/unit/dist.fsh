// `fishc dist`'s archives, checksums, build arguments and sysroots, in process through the
// compiler's dist module. Building for each target runs fishc and clang for it, which these tests
// leave to the CLI.
import { gunzipSync } from "node:zlib";
import { untar } from "../../src/tar.fsh";
import {
  archive,
  archiveName,
  buildArgs,
  buildEnv,
  checksumLine,
  sysrootVariable,
} from "../../src/dist.fsh";

function is(got: string, want: string, what: string): void {
  assert(got === want, `${what}:\n--- expected\n${want}\n--- got\n${got}`);
}

function pack(binary: Uint8Array): Uint8Array throws Error {
  try {
    return archive("app", "1.2.0", "x86_64-unknown-linux-musl", binary);
  } catch (e) {
    throw new Error(`can't pack: ${e.message}`);
  }
}

function gunzip(packed: Uint8Array): Uint8Array throws Error {
  try {
    return new Uint8Array(gunzipSync(packed));
  } catch (e) {
    throw new Error(`can't unzip: ${e.message}`);
  }
}

test("an archive holds the binary, executable, under a directory named for the package, version and target, the same bytes each time", () => {
  const binary = new Uint8Array([0x7f, 0x45, 0x4c, 0x46, 1, 2, 3]);
  const packed = pack(binary.slice());
  const raw = gunzip(packed.slice());
  const files = untar(raw.slice(), 1 << 20);
  is(
    files.map((f) => f.path).join(","),
    "app-1.2.0-x86_64-unknown-linux-musl/app",
    "the path inside",
  );
  is(
    Array.from(raw.slice(100, 107))
      .map((b) => String.fromCharCode(b as u16))
      .join(""),
    "0000755",
    "the mode in the entry's header",
  );
  is(
    Array.from(files[0]!.data).join(","),
    Array.from(binary).join(","),
    "the binary's bytes",
  );
  is(
    Array.from(pack(binary.slice())).join(","),
    Array.from(packed).join(","),
    "reproducible",
  );
  is(
    archiveName("app", "1.2.0", "aarch64-apple-darwin"),
    "app-1.2.0-aarch64-apple-darwin",
    "the name",
  );
});

test("the checksum file is the line sha256sum writes, naming the archive without its directory", () => {
  is(
    checksumLine(
      "ab12",
      "/p/target/dist/app-1.0.0-aarch64-apple-darwin.tar.gz",
    ),
    "ab12  app-1.0.0-aarch64-apple-darwin.tar.gz\n",
    "the line",
  );
});

test("a musl target is built static and a macOS one as a release build, with the flags passed on", () => {
  is(
    buildArgs("aarch64-unknown-linux-musl", "/o/app", ["--locked"]).join(" "),
    "build --release --target aarch64-unknown-linux-musl -o /o/app --locked --static",
    "musl",
  );
  is(
    buildArgs("x86_64-apple-darwin", "/o/app", []).join(" "),
    "build --release --target x86_64-apple-darwin -o /o/app",
    "macOS",
  );
});

test("a target's own sysroot variable takes the place of FISH_SYSROOT for its build", () => {
  is(
    sysrootVariable("x86_64-unknown-linux-musl"),
    "FISH_SYSROOT_X86_64_UNKNOWN_LINUX_MUSL",
    "the variable's name",
  );
  const env: { [name: string]: string } = {
    PATH: "/bin",
    FISH_SYSROOT: "/any",
    FISH_SYSROOT_X86_64_UNKNOWN_LINUX_MUSL: "/musl",
  };
  is(
    buildEnv("x86_64-unknown-linux-musl", env).FISH_SYSROOT!,
    "/musl",
    "its own",
  );
  is(
    buildEnv("aarch64-unknown-linux-musl", env).FISH_SYSROOT!,
    "/any",
    "the shared one",
  );
  is(
    buildEnv("aarch64-unknown-linux-musl", env).PATH!,
    "/bin",
    "the rest kept",
  );
});
