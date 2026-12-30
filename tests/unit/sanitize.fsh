// `fishc build --sanitize address|thread|undefined|memory`, the program, std and the C
// runtime instrumented by one of clang's sanitizers, its reports naming .fsh lines, and
// `--sanitize ownership`, the runtime checking each drop beside them. Resolving the
// target is tested in process; the runtime's compile flags are read from what the native fishc
// hands clang; and every build is the native fishc's. The fetch test's server is a Node child
// process.
import {
  spawnSync,
  spawn as spawnChild,
  type ChildProcess,
} from "std:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  hostTarget,
  instrumented,
  resolveTarget,
  sanitizedTarget,
  staticTarget,
  vendoredFlags,
  type Target,
} from "../../src/target.fsh";
import {
  fishc,
  removed,
  runtimeArgs,
  same,
  scratch,
  text,
} from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function made(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${path}: ${e.message}`);
  }
}

// The message `run` throws, or "" when it throws nothing.
function thrown(run: () => Target throws Error | IoError): string {
  try {
    const _t = run();
    return "";
  } catch (e) {
    return e.message;
  }
}

function throwsWith(
  run: () => Target throws Error | IoError,
  message: string,
): void {
  const got = thrown(run);
  assert(
    got.includes(message),
    `expected a throw containing ${message}, got: ${got === "" ? "no throw" : got}`,
  );
}

function target(run: () => Target throws Error | IoError): Target {
  try {
    return run();
  } catch (e) {
    assert(false, e.message);
    return hostTarget();
  }
}

// Why clang can't build for the host with `kind`, or "" when it can.
function unsupported(kind: string): string {
  return thrown(() => sanitizedTarget(hostTarget(), [kind]));
}

// Fails the test unless clang can build for the host with `kind`: every runner the tests run on
// has both sanitizers' runtimes, so one going missing is a broken lookup, not a reason to skip.
function need(kind: string): void {
  const why = unsupported(kind);
  assert(
    why === "",
    `clang can't build for the host with the ${kind} sanitizer: ${why}`,
  );
}

type Ran = { code: i64; out: string; err: string };

// Builds `src` as `main.fsh` in the directory `name` under `root` with `args`, then runs it.
function run(root: string, name: string, src: string, args: string[]): Ran {
  const dir = join(root, name);
  made(dir);
  write(join(dir, "main.fsh"), src);
  const built = fishc(dir, ["build", "main.fsh", "-o", "main", ...args]);
  assert(
    built.code === 0,
    `building ${name} exited with ${built.code}:\n${built.err}`,
  );
  const done = spawnSync(join(dir, "main"), [], { cwd: dir });
  return {
    code: done.status ?? -1,
    out: text(done.stdout),
    err: text(done.stderr),
  };
}

function has(_tool: string): string | null {
  return "/bin/lld";
}

// A runtime directory lookup giving `dir` for every triple.
function inside(
  dir: string,
): (triple: string) => string throws IoError | Error {
  return move (_t: string) => dir.clone();
}

function anywhere(_triple: string): string {
  return "/runtime";
}

test(
  "a sanitizer instruments every compile and keeps frame pointers",
  () => {
    const root = scratch("fish-sanitize-");
    // A runtime directory holding no sanitizer library refuses the target.
    throwsWith(
      () =>
        sanitizedTarget(
          hostTarget(),
          ["address"],
          "aarch64-apple-darwin",
          inside(root),
        ),
      "fishc build: clang has no address sanitizer runtime for aarch64-apple-darwin; build for a target it has one for, such as the host's own",
    );
    const dir = join(root, "runtime");
    made(dir);
    write(join(dir, "libclang_rt.tsan_osx_dynamic.dylib"), "");
    write(join(dir, "libclang_rt.asan-x86_64.a"), "");
    const mac = target(() =>
      sanitizedTarget(
        hostTarget(),
        ["thread"],
        "aarch64-apple-darwin",
        inside(dir),
      ),
    );
    const wanted: Target = {
      triple: "",
      compile: ["-fsanitize=thread", "-fno-omit-frame-pointer"],
      link: [],
      ar: "ar",
      sanitize: "thread",
    };
    assert(mac === wanted, `the thread target: ${JSON.stringify(mac)}`);
    const linux = target(() =>
      resolveTarget(
        "x86_64-unknown-linux-gnu",
        "/s",
        "aarch64-apple-darwin",
        has,
      ),
    );
    const address = target(() =>
      sanitizedTarget(
        resolveTarget(
          "x86_64-unknown-linux-gnu",
          "/s",
          "aarch64-apple-darwin",
          has,
        ),
        ["address"],
        "aarch64-apple-darwin",
        inside(dir),
      ),
    );
    assert(
      address.compile ===
        [...linux.compile, "-fsanitize=address", "-fno-omit-frame-pointer"],
      `the address target's compile flags: ${JSON.stringify(address.compile)}`,
    );
    throwsWith(
      () =>
        sanitizedTarget(
          resolveTarget(
            "x86_64-unknown-linux-gnu",
            "/s",
            "aarch64-apple-darwin",
            has,
          ),
          ["thread"],
          "aarch64-apple-darwin",
          inside(dir),
        ),
      "clang has no thread sanitizer runtime for x86_64-unknown-linux-gnu",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "one known sanitizer at a time, for a target clang has its runtime for",
  () => {
    throwsWith(
      () =>
        sanitizedTarget(
          hostTarget(),
          ["leak"],
          "aarch64-apple-darwin",
          anywhere,
        ),
      "fishc build: unknown sanitizer 'leak'; use one of address, thread, undefined, memory, ownership",
    );
    throwsWith(
      () =>
        sanitizedTarget(
          hostTarget(),
          ["address", "thread"],
          "aarch64-apple-darwin",
          anywhere,
        ),
      "fishc build: --sanitize takes one sanitizer at a time; address and thread can't instrument the same build",
    );
    throwsWith(
      () =>
        sanitizedTarget(
          resolveTarget(
            "x86_64-unknown-linux-musl",
            "/s",
            "aarch64-apple-darwin",
            has,
          ),
          ["address"],
          "aarch64-apple-darwin",
          anywhere,
        ),
      "clang has no address sanitizer runtime for x86_64-unknown-linux-musl",
    );
    throwsWith(
      () =>
        sanitizedTarget(
          staticTarget(
            resolveTarget(
              "x86_64-unknown-linux-musl",
              "/s",
              "aarch64-apple-darwin",
              has,
            ),
            "aarch64-apple-darwin",
          ),
          ["thread"],
          "aarch64-apple-darwin",
          anywhere,
        ),
      "fishc build: --sanitize=thread links clang's sanitizer runtime, which a --static build can't; leave out one of them",
    );
  },
  { timeout: 120_000 },
);

function sanitizing(kind: string): Target {
  return { triple: "", compile: [], link: [], ar: "ar", sanitize: kind };
}

test(
  "each definition in the IR is marked for the sanitizer, and an unsanitized build's left alone",
  () => {
    const ir =
      'define internal void @"fsh.constants"() {\ndefine internal { i64, ptr } @"fsh.f"(ptr %p) uwtable personality ptr @__gcc_personality_v0 {\ndeclare void @free(ptr)\n  ; define x {';
    same(
      instrumented(ir, sanitizing("thread")),
      'define internal void @"fsh.constants"() sanitize_thread noinline {\ndefine internal { i64, ptr } @"fsh.f"(ptr %p) sanitize_thread noinline uwtable personality ptr @__gcc_personality_v0 {\ndeclare void @free(ptr)\n  ; define x {',
      "the thread-sanitized IR",
    );
    assert(
      instrumented(ir, sanitizing("address")).includes(
        "sanitize_address noinline uwtable personality",
      ),
      "the address-sanitized IR",
    );
    same(instrumented(ir, hostTarget()), ir, "the unsanitized IR");
    // A symbol can hold a space, and so the word itself.
    const named =
      'define internal i64 @"fsh.C.static uwtable"() uwtable personality ptr @__gcc_personality_v0 {';
    same(
      instrumented(named, sanitizing("address")),
      'define internal i64 @"fsh.C.static uwtable"() sanitize_address noinline uwtable personality ptr @__gcc_personality_v0 {',
      "a symbol holding uwtable",
    );
  },
  { timeout: 120_000 },
);

// Read from builds rather than from `runtimeUnits`, so the host needs the address sanitizer's
// runtime for this one.
test(
  "an instrumented runtime is cached apart from a plain one, a dev build's at -O1",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const file = join(root, "hello.fsh");
    write(file, `function main() { console.log("hello"); }\n`);
    const [plain, plainName] = runtimeArgs(root, file, []);
    const [address, addressName] = runtimeArgs(root, file, [
      "--sanitize",
      "address",
    ]);
    const words = plain.split(" ");
    // -O1 stands in for -O0 and for the instruction selector ARM64 Linux picks beside it, which
    // only -O0 uses.
    same(
      address,
      [
        "-x",
        "c",
        "-",
        "-fsanitize=address",
        "-fno-omit-frame-pointer",
        ...words
          .slice(3)
          .filter((a) => a !== "-fno-global-isel")
          .map((a) => (a === "-O0" ? "-O1" : a)),
      ].join(" "),
      "the address-sanitized runtime's flags",
    );
    assert(words.includes("-O0"), `the plain runtime's flags: ${plain}`);
    same(
      `${plainName} ${addressName}`,
      "runtime runtime",
      "the runtimes' object names",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "--sanitize refused where it can't apply",
  () => {
    const root = scratch("fish-sanitize-");
    write(
      join(root, "lib.fsh"),
      "export function f(): i64 {\n  return 1;\n}\n",
    );
    const checks: [string[], string][] = [
      [
        ["build", "lib.fsh", "--sanitize", "address", "--lib", "-o", "libf.a"],
        "2 fishc build: '--sanitize' can't build a library; build the program that uses it with '--sanitize' instead\n",
      ],
      [
        ["build", "lib.fsh", "--sanitize", "address", "--emit-llvm"],
        "2 fishc build: '--emit-llvm' prints the IR before clang instruments it, so '--sanitize' doesn't apply; leave it out\n",
      ],
      [
        ["run", "lib.fsh", "--sanitize", "address"],
        "2 fishc run: '--sanitize' instruments a build; build with 'fishc build --sanitize address|thread|undefined|memory|ownership', then run the binary it writes\n",
      ],
      [
        ["check", "lib.fsh", "--sanitize", "address"],
        "2 fishc check: '--sanitize' instruments a build; build with 'fishc build --sanitize address|thread|undefined|memory|ownership', then run the binary it writes\n",
      ],
      [
        ["watch", "lib.fsh", "--sanitize", "address"],
        "2 fishc watch: '--sanitize' instruments a build; build with 'fishc build --sanitize address|thread|undefined|memory|ownership', then run the binary it writes\n",
      ],
      [
        ["build", "lib.fsh", "--sanitize", "memory", "--link", "z"],
        "2 fishc build: '--sanitize memory' takes every value an uninstrumented library writes for uninitialized, so it doesn't go with '--link' libraries; build with '--sanitize address' instead\n",
      ],
      [
        ["build", "lib.fsh", "--sanitize=address,thread"],
        "1 fishc build: --sanitize takes one sanitizer at a time; address and thread can't instrument the same build\n",
      ],
      [
        ["build", "lib.fsh", "--sanitize", "address", "--sanitize", "thread"],
        "1 fishc build: --sanitize takes one sanitizer at a time; address and thread can't instrument the same build\n",
      ],
      [
        ["build", "lib.fsh", "--sanitize", "ownership", "--release"],
        "2 fishc build: '--sanitize ownership' adds a debug build's checks to its runtime, so it doesn't go with '--release'; leave one of them out\n",
      ],
      [
        ["build", "lib.fsh", "--sanitize", "address,ownership", "--leaks"],
        "2 fishc build: '--sanitize ownership' counts what is left undropped itself, so '--leaks' doesn't go with it; leave one of them out\n",
      ],
    ];
    for (const [args, want] of checks) {
      const got = fishc(root, args.clone());
      same(`${got.code} ${got.err}`, want, `fishc ${args.join(" ")}`);
    }
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "the address sanitizer reports a use after free at its .fsh lines",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const src = `declare function malloc(size: usize): MutPtr<i64>;
declare function free(p: MutPtr<i64>): void;

function main() {
  const p = unsafe { malloc(8) };
  unsafe {
    p.write(1);
    free(p);
  }
  console.log(unsafe { p.read() });
}
`;
    const got = run(root, "use-after-free", src, ["--sanitize", "address"]);
    assert(got.code !== 0, "the program exited with 0");
    assert(
      got.err.includes("ERROR: AddressSanitizer: heap-use-after-free"),
      `stderr:\n${got.err}`,
    );
    assert(
      /READ of size 8 [^\n]*\n\s+#0 [^\n]* in fsh\.main [^\n]*main\.fsh:10/.test(
        got.err,
      ),
      `no read at main.fsh:10 in:\n${got.err}`,
    );
    assert(
      /freed by thread T0 here:\n[^\n]*\n\s+#1 [^\n]* in fsh\.main [^\n]*main\.fsh:8/.test(
        got.err,
      ),
      `no free at main.fsh:8 in:\n${got.err}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// Fails the test unless the program ran clean, giving `out`.
function clean(got: Ref<Ran>, out: string): void {
  same(got.err, "", "stderr");
  same(`${got.code} ${got.out}`, `0 ${out}`, "the exit code and stdout");
}

test(
  "ownership goes beside one of clang's sanitizers, or alone",
  () => {
    const root = scratch("fish-sanitize-");
    const dir = join(root, "runtime");
    made(dir);
    write(join(dir, "libclang_rt.tsan_osx_dynamic.dylib"), "");
    const alone = target(() =>
      sanitizedTarget(
        hostTarget(),
        ["ownership"],
        "aarch64-apple-darwin",
        anywhere,
      ),
    );
    const plain: Target = {
      triple: "",
      compile: [],
      link: [],
      ar: "ar",
      ownership: true,
    };
    assert(alone === plain, `the ownership target: ${JSON.stringify(alone)}`);
    const both = target(() =>
      sanitizedTarget(
        hostTarget(),
        ["thread", "ownership"],
        "aarch64-apple-darwin",
        inside(dir),
      ),
    );
    const wanted: Target = {
      triple: "",
      compile: ["-fsanitize=thread", "-fno-omit-frame-pointer"],
      link: [],
      ar: "ar",
      sanitize: "thread",
      ownership: true,
    };
    assert(
      both === wanted,
      `the thread and ownership target: ${JSON.stringify(both)}`,
    );
    throwsWith(
      () =>
        sanitizedTarget(
          hostTarget(),
          ["address", "thread", "ownership"],
          "aarch64-apple-darwin",
          anywhere,
        ),
      "fishc build: --sanitize takes one sanitizer at a time; address and thread can't instrument the same build",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// Strings, arrays, an Rc and a closure, each made, shared, moved and dropped.
const OWNING = `class Node {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}

function main() {
  let words: string[] = [];
  for (let i = 0; i < 100; i++) words.push(\`word \${i}\`);
  const kept = words.slice(10, 20);
  const shared = new Rc(new Node(kept.join(",")));
  const other = shared.clone();
  const length = () => other.name.length;
  console.log(length(), words.length, shared.name.slice(0, 7));
}
`;

test(
  "--sanitize ownership runs a safe program clean, and stops at a block dropped twice as fishc's bug",
  () => {
    const root = scratch("fish-sanitize-");
    clean(
      run(root, "owning", OWNING, ["--sanitize", "ownership"]),
      "79 100 word 10\n",
    );
    const twice = `declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(p: MutPtr<u8>): void;

function main() {
  unsafe {
    const p = fsh_rt_alloc(16);
    fsh_rt_free(p);
    fsh_rt_free(p);
  }
}
`;
    const got = run(root, "twice", twice, ["--sanitize", "ownership"]);
    assert(got.code !== 0, "the program exited with 0");
    same(
      got.err,
      "fish: ownership: a value was dropped twice; safe Fish can't do this, so it is a bug in fishc, not in the program\n",
      "stderr",
    );
    const left = run(
      root,
      "left",
      "declare function fsh_rt_alloc(size: i64): MutPtr<u8>;\n\nfunction main() {\n  unsafe { fsh_rt_alloc(8); }\n}\n",
      ["--sanitize", "ownership"],
    );
    same(
      `${left.code} ${left.err}`,
      "0 fish: leaked 1 allocations\n",
      "a block never dropped",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "--sanitize address,ownership runs a safe program clean",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    clean(
      run(root, "owning", OWNING, ["--sanitize", "address,ownership"]),
      "79 100 word 10\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// A field a check narrowed is read, written and lent inside its union's payload, through a class's
// boxed field and a parameter whose argument stores the field as a narrower type.
test(
  "narrowed fields run clean under the address sanitizer",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const src = `class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
type Box = { label: string | null }
function shout(s: Mut<string>) {
  s = s + "!"
}
function clear(o: Mut<string | null>) {
  o = null
}
function len(b: Box): usize {
  return b.label !== null ? b.label.length : 0
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  for (let i = 0; i < 2; i++) {
    if (n.next !== null) {
      n.next.value = n.next.value + 3
      n.next.bump()
      console.log(n.next.value)
      reset(n)
    }
  }
  let b: Box = { label: "hi" }
  if (b.label !== null) {
    shout(b.label)
    console.log(b.label)
    clear(b.label)
  }
  const wide = { label: "abc", extra: 1 }
  const empty = { label: null, extra: 2 }
  console.log(len(b), len(wide), len(empty))
}
`;
    clean(
      run(root, "narrowed-fields", src, ["--sanitize", "address"]),
      "15\nhi!\n0 3 0\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// References held in Option fields and in a tagged union's members are pointers in the payload,
// read and written through once narrowed, with nothing dropped through them.
test(
  "unions holding references run clean under the address sanitizer",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const src = `class Expr {
  text: string
  constructor(text: string) {
    this.text = text
  }
}
class Stmt {
  line: i64 = 3
}
type AnyNode = { of: "expr"; node: Ref<Expr> } | { of: "stmt"; node: Mut<Stmt> }
class Holder {
  item: Ref<Expr> | undefined
  constructor(item: Ref<Expr> | undefined) {
    this.item = item
  }
}
function show(n: Ref<AnyNode>): string {
  if (n.of === "expr") return n.node.text + "!"
  return \`line \${n.node.line}\`
}
function main() {
  const e = new Expr("hello")
  let s = new Stmt()
  const h = new Holder(e)
  if (h.item !== undefined) console.log(h.item.text)
  const a: AnyNode = { of: "expr", node: e }
  console.log(show(a))
  const b: AnyNode = { of: "stmt", node: s }
  if (b.of === "stmt") b.node.line = 9
  console.log(show(b))
  console.log(s.line)
}
`;
    clean(
      run(root, "union-refs", src, ["--sanitize", "address"]),
      "hello\nhello!\nline 9\n9\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// An array of references holds pointers it never frees through: pushed, read, written, popped
// and looped over, with the buffer freed once and nothing its elements point at freed with it.
test(
  "arrays of references run clean under the address sanitizer",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const src = `class Expr {
  text: string
  constructor(text: string) {
    this.text = text
  }
}
type AnyNode = { of: "expr"; node: Ref<Expr> } | { of: "none" }
class Stack {
  items: Ref<Expr>[] = []
  add(this: Mut<this>, e: Ref<Expr>) {
    this.items.push(e)
  }
}
function main() {
  const a = new Expr("a" + 1)
  const b = new Expr("b" + 2)
  let st: Ref<Expr>[] = [a]
  for (let i = 0; i < 40; i++) st.push(i % 2 === 0 ? a : b)
  st[0] = b
  let total = 0
  for (const e of st) total += e.text.length
  while (st.length > 3) st.pop()
  const top = st.pop()!
  console.log(total, st.length, top.text)
  let nodes: AnyNode[] = [{ of: "expr", node: a }, { of: "none" }]
  nodes.push({ of: "expr", node: b })
  for (const n of nodes) console.log(n.of === "expr" ? n.node.text : n.of)
  const last = nodes.pop()!
  if (last.of === "expr") console.log(last.node.text)
  let held = new Stack()
  held.add(a)
  held.add(b)
  console.log(held.items[1].text, held.items.length)
}
`;
    clean(
      run(root, "ref-arrays", src, ["--sanitize", "address"]),
      "82 2 b2\na1\nnone\nb2\nb2\nb2 2\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// The array methods copy pointers between buffers and free each buffer once: copies, joins,
// inserts, spreads, clones and what a callback gives back, with the referents untouched.
test(
  "array methods over references run clean under the address sanitizer",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const src = `class Expr {
  text: string
  constructor(text: string) {
    this.text = text
  }
}
function main() {
  const a = new Expr("a" + 1)
  const b = new Expr("b" + 2)
  const c = new Expr("c" + 3)
  let st: Ref<Expr>[] = [a, b]
  for (let i = 0; i < 20; i++) st.push(i % 2 === 0 ? a : b)
  const firsts = st.filter((e) => e.text === "a1").concat(st.slice(0, 2)).toReversed()
  st.unshift(c)
  st.splice(1, 2, c, c)
  const swapped = st.with(0, a).toSpliced(1, 1, b)
  const copy = [...st, c].clone()
  const texts = st.map((e) => e).toSorted((p, q) => p.text < q.text ? -1 : p.text > q.text ? 1 : 0)
  const longest = st.reduce((best, e) => e.text.length > best.text.length ? e : best)
  let owned = [new Expr("o" + 1), new Expr("o" + 2)]
  const lent = owned.map((e) => e)
  console.log(firsts.length, firsts[0].text, st.at(0)!.text, st.find((e) => e.text === "b2")!.text)
  console.log(swapped.length, swapped[0].text, swapped[1].text, copy.length, texts[0].text, longest.text)
  console.log(lent[1].text, st.shift()!.text, st.length)
  console.log([a, b].slice(1))
}
`;
    clean(
      run(root, "ref-array-methods", src, ["--sanitize", "address"]),
      "13 b2 c3 b2\n23 a1 b2 24 a1 c3\no2 c3 22\n[ Expr { text: 'b2' } ]\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// A Fish program answering one request with "ok" and writing what it was sent: its method, path,
// x-tag header and body. It is built without a sanitizer, so only the client is instrumented.
function server(): string {
  return String.raw`import { renameSync, writeFileSync } from "std:fs";

// Answers one request with "ok", writing its method, path, x-tag header and body to the file its
// second argument names, once it has told the port it listens on through the file its first names.
async function main(): Promise<void> throws IoError {
  const [portFile, seenFile] = [process.argv[2]!, process.argv[3]!];
  const listener = await TcpListener.bind("127.0.0.1", 0);
  writeFileSync(portFile + ".part", String(listener.port));
  renameSync(portFile + ".part", portFile);
  const conn = await listener.accept();
  let got: u8[] = [];
  let head = -1;
  let length = 0;
  while (head < 0 || got.length < (head as usize) + length) {
    const more = await conn.read(4096);
    if (more.length === 0) break;
    for (const b of more) got.push(b);
    const sofar = new TextDecoder().decode(got);
    if (head < 0 && sofar.includes("\r\n\r\n")) {
      head = sofar.indexOf("\r\n\r\n") + 4;
      for (const line of sofar.slice(0, head).split("\r\n")) if (line.toLowerCase().startsWith("content-length:")) length = (parseInt(line.slice(15).trim()) ?? 0) as usize;
    }
  }
  const request = new TextDecoder().decode(got);
  const lines = request.slice(0, head < 0 ? request.length as i64 : head).split("\r\n");
  const [method, path] = [lines[0]!.split(" ")[0]!, lines[0]!.split(" ")[1]!.split("?")[0]!];
  let tag = "null";
  for (const line of lines) if (line.toLowerCase().startsWith("x-tag:")) tag = line.slice(6).trim();
  writeFileSync(seenFile, method + " " + path + " " + tag + " " + (head < 0 ? "" : request.slice(head)));
  await conn.write(new TextEncoder().encode("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"));
}
`;
}

function readOr(path: string): string {
  try {
    return existsSync(path) ? readFileSync(path, "utf8") : "";
  } catch (_e) {
    return "";
  }
}

// Clang's -O0 code for AArch64 misread large aggregates passed to address-sanitized functions,
// so fetch's init arrived empty and the request went out as a bare GET.
test(
  "an address-sanitized fetch sends the method, headers and body it was given",
  async () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const peer = join(root, "peer");
    made(peer);
    write(join(peer, "main.fsh"), server());
    const madePeer = fishc(peer, ["build", "main.fsh", "-o", "server"]);
    same(madePeer.err, "", "building the server");
    const portFile = join(root, "port");
    const seenFile = join(root, "seen");
    let node: ChildProcess | null = null;
    try {
      node = spawnChild(join(peer, "server"), [portFile, seenFile], {
        stdio: "ignore",
      });
    } catch (e) {
      assert(false, `can't start the server: ${e.message}`);
    }
    const deadline = Date.now() + 5000;
    while (readOr(portFile) === "" && Date.now() < deadline) await sleep(20);
    const port = readOr(portFile);
    let failure = port === "" ? "the server never said its port" : "";
    if (failure === "") {
      const dir = join(root, "fetch");
      made(dir);
      write(
        join(dir, "main.fsh"),
        `async function main(): Promise<void> throws IoError | AbortError {
  let headers = new Headers();
  headers.set("x-tag", "t1");
  const res = await fetch("http://127.0.0.1:${port}/up", { method: "POST", headers, body: "y".repeat(10) });
  const text = await res.text();
  console.log(res.status, text);
}
`,
      );
      const built = fishc(dir, [
        "build",
        "main.fsh",
        "-o",
        "main",
        "--sanitize",
        "address",
      ]);
      if (built.err !== "" || built.code !== 0)
        failure = `building the program exited with ${built.code}:\n${built.err}`;
      else {
        const ran = spawnSync(join(dir, "main"), [], { cwd: dir });
        const got = `${ran.status ?? -1} ${text(ran.stdout)}${text(ran.stderr)}`;
        if (got !== "0 200 ok\n")
          failure = `the program gave, as its exit code, stdout and stderr:\n${got}`;
      }
    }
    if (node !== null) {
      node.kill("SIGKILL");
      const _code = await node.exited;
    }
    assert(failure === "", failure);
    same(
      readOr(seenFile),
      "POST /up t1 yyyyyyyyyy",
      "what the server was sent",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "the thread sanitizer reports two tasks racing on raw memory",
  () => {
    need("thread");
    const root = scratch("fish-sanitize-");
    // Each task waits for the other to have started before it writes, in a function that isn't
    // async: an async loop stops every 10 ms to let others run, so one worker could take the tasks
    // in turn, which is no race. Waiting here holds the worker, so the other must start on a second
    // one. The wait is bounded by time, so a machine with one worker fails the test rather than
    // hanging it.
    const src = `type Gate = { started: Atomic<i64> };
function bump(address: usize, gate: shared<Gate>): void {
  gate.started.add(1);
  const until = Date.now() + 30000;
  while (gate.started.load() < 2 && Date.now() < until) {}
  if (gate.started.load() < 2) console.log("the other task never started");
  for (let i = 0; i < 100000; i++) {
    unsafe {
      const p = address as MutPtr<i64>;
      p.write(p.read() + 1);
    }
  }
}

async function bumped(address: usize, gate: shared<Gate>): Promise<i64> {
  bump(address, gate);
  return 0;
}

async function main() {
  let count = 0;
  const address = unsafe { mutPtrOf(count) as usize };
  const gate = shared<Gate>({ started: new Atomic(0) });
  const a = spawn(bumped(address, gate.clone()));
  const b = spawn(bumped(address, gate.clone()));
  await a;
  await b;
  console.log("done");
}
`;
    const got = run(root, "race", src, ["--sanitize", "thread"]);
    assert(got.code !== 0, `the program exited with 0:\n${got.out}`);
    assert(
      got.err.includes("WARNING: ThreadSanitizer: data race"),
      `stderr:\n${got.err}`,
    );
    assert(
      /#0 fsh\.bump [^\n]*main\.fsh:10/.test(got.err),
      `no race at main.fsh:10 in:\n${got.err}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "the runtime's executor, channels, locks and blocking pool run clean under the thread sanitizer",
  () => {
    need("thread");
    const root = scratch("fish-sanitize-");
    const src = `class Pool {
  hits: Atomic<i64> = new Atomic(0);
  log: Lock<string[]> = new Lock<string[]>([]);
}

type State = { count: i64; pool: Pool };

async function work(state: shared<State>, out: Channel<i64>, n: i64): Promise<i64> {
  for (let i = 0; i < 50; i++) {
    state.pool.hits.add(1);
    state.update((s) => s.count++);
    if (i % 10 === 0) await yieldNow();
  }
  state.pool.log.update((l) => l.push("task" + n));
  await out.send(n);
  return n;
}

async function spin(): Promise<i64> {
  let n = 0;
  while (true) n++;
  return n;
}

async function main() {
  const state = shared<State>({ count: 0, pool: new Pool() });
  const out = new Channel<i64>(4);
  let handles: JoinHandle<i64>[] = [];
  for (let n = 0; n < 8; n++) handles.push(spawn(work(state.clone(), out.clone(), n)));
  let sum = 0;
  for (let n = 0; n < 8; n++) {
    const v = await out.receive();
    sum += v!;
  }
  for (let n = 0; n < 8; n++) await handles.pop()!;
  const blocked = await spawnBlocking(() => 6 * 7);
  const count = state.update((s) => s.count);
  console.log(sum, count, state.pool.hits.load(), state.pool.log.update((l) => l.length), blocked);
  // Main ends while a task is still busy, so the runtime abandons its workers.
  const _busy = spawn(spin());
}
`;
    clean(
      run(root, "clean", src, ["--sanitize", "thread"]),
      "28 400 400 8 42\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "the undefined behavior sanitizer finds its runtime per target and leaves Fish's IR as it is",
  () => {
    const root = scratch("fish-sanitize-");
    const dir = join(root, "runtime");
    made(dir);
    write(join(dir, "libclang_rt.ubsan_osx_dynamic.dylib"), "");
    write(join(dir, "libclang_rt.ubsan_standalone-x86_64.a"), "");
    const mac = target(() =>
      sanitizedTarget(
        hostTarget(),
        ["undefined"],
        "aarch64-apple-darwin",
        inside(dir),
      ),
    );
    const wanted: Target = {
      triple: "",
      compile: ["-fsanitize=undefined", "-fno-omit-frame-pointer"],
      link: [],
      ar: "ar",
      sanitize: "undefined",
    };
    assert(mac === wanted, `the undefined target: ${JSON.stringify(mac)}`);
    const linux = target(() =>
      sanitizedTarget(
        resolveTarget(
          "x86_64-unknown-linux-gnu",
          "/s",
          "aarch64-apple-darwin",
          has,
        ),
        ["undefined"],
        "aarch64-apple-darwin",
        inside(dir),
      ),
    );
    assert(
      linux.sanitize === "undefined",
      `the Linux target: ${JSON.stringify(linux)}`,
    );
    throwsWith(
      () =>
        sanitizedTarget(
          hostTarget(),
          ["address", "undefined"],
          "aarch64-apple-darwin",
          anywhere,
        ),
      "fishc build: --sanitize takes one sanitizer at a time; address and undefined can't instrument the same build",
    );
    const ir = 'define internal void @"fsh.constants"() {\n';
    same(instrumented(ir, sanitizing("undefined")), ir, "the IR under UBSan");
    removed(root);
  },
  { timeout: 120_000 },
);

// The C runtime is what UBSan instruments, so a program using strings, arrays, maps and numbers
// running with nothing on stderr is the runtime free of what UBSan checks along those paths.
test(
  "a program runs clean under the undefined behavior sanitizer",
  () => {
    need("undefined");
    const root = scratch("fish-sanitize-");
    const src = `function main() {
  let words: string[] = []
  for (let i = 0; i < 20; i++) words.push(\`w\${i}\`)
  let counts = new Map<string, i64>()
  const joined = words.join(",")
  for (const w of words) counts.set(w, 1)
  console.log(joined.length, counts.size, (1.5 * 4).toFixed(1))
}
`;
    clean(
      run(root, "ubsan-clean", src, ["--sanitize", "undefined"]),
      "69 20 6.0\n",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// Clang has MemorySanitizer's runtime for Linux alone, so a Mac refuses it, naming the target.
test(
  "the memory sanitizer tracks origins, marks Fish's IR and is found for Linux only",
  () => {
    const root = scratch("fish-sanitize-");
    const dir = join(root, "runtime");
    made(dir);
    write(join(dir, "libclang_rt.msan-x86_64.a"), "");
    throwsWith(
      () =>
        sanitizedTarget(
          hostTarget(),
          ["memory"],
          "aarch64-apple-darwin",
          inside(dir),
        ),
      "fishc build: clang has no memory sanitizer runtime for aarch64-apple-darwin",
    );
    const linux = target(() =>
      resolveTarget(
        "x86_64-unknown-linux-gnu",
        "/s",
        "aarch64-apple-darwin",
        has,
      ),
    );
    const memory = target(() =>
      sanitizedTarget(
        resolveTarget(
          "x86_64-unknown-linux-gnu",
          "/s",
          "aarch64-apple-darwin",
          has,
        ),
        ["memory"],
        "aarch64-apple-darwin",
        inside(dir),
      ),
    );
    assert(
      memory.compile ===
        [
          ...linux.compile,
          "-fsanitize=memory",
          "-fno-omit-frame-pointer",
          "-fsanitize-memory-track-origins",
        ],
      `the memory target's compile flags: ${JSON.stringify(memory.compile)}`,
    );
    same(memory.sanitize ?? "", "memory", "the memory target's sanitizer");
    const ir = 'define internal void @"fsh.constants"() {\n';
    same(
      instrumented(ir, sanitizing("memory")),
      'define internal void @"fsh.constants"() sanitize_memory noinline {\n',
      "the IR under MSan",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// Run where clang has the runtime, Linux. libc is left uninstrumented: the sanitizer's runtime
// intercepts its calls, so a program printing, formatting and reading files runs clean.
test(
  "the memory sanitizer reports a read of uninitialized memory at its .fsh lines, and nothing else",
  () => {
    const why = unsupported("memory");
    if (why !== "") skip(why);
    const root = scratch("fish-sanitize-");
    const bad = `declare function malloc(size: usize): MutPtr<i64>;

function main() {
  const p = unsafe { malloc(8) };
  const v = unsafe { p.read() };
  if (v > 3) {
    console.log("big");
  }
}
`;
    const got = run(root, "uninitialized", bad, ["--sanitize", "memory"]);
    assert(got.code !== 0, "the program exited with 0");
    assert(
      got.err.includes("WARNING: MemorySanitizer: use-of-uninitialized-value"),
      `stderr:\n${got.err}`,
    );
    assert(
      /#0 [^\n]* in fsh\.main [^\n]*main\.fsh:6/.test(got.err),
      `no read at main.fsh:6 in:\n${got.err}`,
    );
    assert(
      /created by a heap allocation\n[\s\S]* in fsh\.main [^\n]*main\.fsh:4/.test(
        got.err,
      ),
      `no allocation at main.fsh:4 in:\n${got.err}`,
    );
    const src = `import { readFileSync, writeFileSync } from "node:fs";
function main(): void throws IoError {
  let words = ["pear", "apple", "fig"]
  words.sort()
  let counts = new Map<string, i64>()
  for (const w of words) counts.set(w, w.length as i64)
  console.log(words.join(","), counts.get("fig"), 1.5, 12345678901, true)
  writeFileSync("out.txt", JSON.stringify({ a: 1, b: "two" }))
  console.log(readFileSync("out.txt", "utf8").toUpperCase())
}
`;
    clean(
      run(root, "msan-clean", src, ["--sanitize", "memory"]),
      'apple,fig,pear 3 1.5 12345678901 true\n{"A":1,"B":"TWO"}\n',
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "a spawned task's panic is not a false AddressSanitizer report",
  () => {
    need("address");
    const root = scratch("fish-sanitize-");
    const src = `async function boom(): Promise<i64> {
  panic("task failed");
}
async function main(): Promise<void> {
  try {
    await spawn(boom()).join();
  } catch (e) {
    console.log("caught", e.message);
  }
}
`;
    const got = run(root, "asan-task-panic", src, ["--sanitize", "address"]);
    assert(got.code === 0, `exit code ${got.code}\nstderr:\n${got.err}`);
    same(got.out, "caught task failed\n", "stdout");
    assert(
      !got.err.includes("AddressSanitizer"),
      `unexpected ASan report:\n${got.err}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test("vendored C flags disable UBSan when undefined sanitizer is active", () => {
  const withUbsan = vendoredFlags([
    "-fsanitize=undefined",
    "-fno-omit-frame-pointer",
  ]);
  same(
    withUbsan.join(" "),
    "-fsanitize=undefined -fno-omit-frame-pointer -fno-sanitize=undefined",
    "UBSan vendored flags",
  );
  const withAsan = vendoredFlags([
    "-fsanitize=address",
    "-fno-omit-frame-pointer",
  ]);
  same(
    withAsan.join(" "),
    "-fsanitize=address -fno-omit-frame-pointer",
    "ASan vendored flags",
  );
  same(vendoredFlags([]).join(" "), "", "empty vendored flags");
});
