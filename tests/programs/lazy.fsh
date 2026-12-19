// case: lazy_async
const later = lazy(async () => 1);

function main() {
  console.log(later);
}
// error: a lazy value's initializer takes no parameters, no type parameters and isn't async
// case: lazy_elsewhere
function main() {
  const x = lazy(() => 1);
}
// error: 'lazy' makes a top-level const initialised on its first use, as in 'const config = lazy(() => load())'
// case: lazy_once
class Config {
  port: i64;
  name: string;
  tags: string[];
  constructor(port: i64, name: string) {
    this.port = port;
    this.name = name;
    this.tags = ["a" + 1, "b"];
  }
}

const made = new Atomic(0);

const config = lazy(() => {
  made.add(1);
  console.log("making config");
  return new Config(8080, "fish" + made.load());
});

const answer: Lazy<i64> = lazy(() => {
  console.log("making answer");
  return 40 + config.port - 8078;
});

const greeting = lazy(() => "hello " + config.name);

function describe(c: Ref<Config>): string {
  return `${c.name}:${c.port}`;
}

function main() {
  console.log("start", made.load());
  console.log(config.port);
  console.log(describe(config), config.tags.length);
  console.log(answer + 1, answer);
  console.log(greeting);
  console.log("made", made.load());
}
// expect: start 0
// expect: making config
// expect: 8080
// expect: fish1:8080 2
// expect: making answer
// expect: 43 42
// expect: hello fish1
// expect: made 1
// case: lazy_threads
const made = new Atomic(0);

const table = lazy(() => {
  made.add(1);
  let out: i64[] = [];
  for (let i = 0; i < 1000; i++) out.push(i * i);
  return out;
});

async function sum(): Promise<i64> {
  let total = 0;
  for (const x of table) total += x;
  return total;
}

async function main() {
  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 8; i++) handles.push(spawn(sum()));
  let all = 0;
  for (let n = 0; n < 8; n++) {
    const h = handles.pop()!;
    const part = await h;
    all += part;
  }
  console.log(all, made.load());
}
// expect: 2662668000 1
// case: lazy_unused
const never = lazy(() => {
  console.log("never made");
  return "x" + 1;
});

function main() {
  console.log("done");
}
// expect: done
// case: lazy_write
const config = lazy(() => ({ port: 1 }));

function main() {
  config.port = 2;
}
// error: 'config' is a lazy top-level const, made once on its first use, so it never changes after
// case: lazy_wrong_type
const config: i64 = lazy(() => 1);

function main() {
  console.log(config);
}
// error: a lazy const's type is 'Lazy<T>', as in 'const config: Lazy<Config> = lazy(() => load())'
