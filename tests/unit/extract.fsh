// Extract function: each parameter's mode, the throws clause, a value used afterwards, an awaited
// selection, and the selections refused.
import { join } from "std:path";
import { extractable, extractFunction } from "../../src/extract.fsh";
import { removed, scratch, write } from "./support.fsh";

const CART = `class Cart {
  items: string[];
  total: i64;
  constructor() {
    this.items = [];
    this.total = 0;
  }
}

function parsePrice(s: string): i64 throws Error {
  const n = parseInt(s) ?? 0;
  if (n < 0) throw new Error("negative");
  return n;
}

function keep(c: Cart): i64 {
  const all = [c];
  return all.length as i64;
}
`;

// `src` with the statements from the first `from` through the end of the first `to` after it
// extracted, or why they can't be.
function extracted(src: string, from: string, to: string): string {
  const dir = scratch("fish-extract-");
  const file = join(dir, "main.fsh");
  write(file, src);
  const start = src.indexOf(from);
  assert(start >= 0, `'${from}' isn't in the source`);
  const end = src.indexOf(to, start) + (to.length as i64);
  let made = "";
  try {
    const got = extractFunction(
      file,
      src,
      new Map<string, string>(),
      start as usize,
      end as usize,
    );
    if (typeof got === "string") made = `refused: ${got}`;
    else
      made =
        src.slice(0, got.start as i64) +
        got.call +
        src.slice(got.end as i64, got.at as i64) +
        got.added +
        src.slice(got.at as i64);
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
  return made;
}

function has(got: string, want: string) {
  assert(got.includes(want), `expected '${want}' in:\n${got}`);
}

test(
  "a written variable is lent mutably, a read one shared or copied, and the selection's errors are declared",
  () => {
    const got = extracted(
      `${CART}
function main() throws Error {
  let cart = new Cart();
  const name = "apple";
  const prices = ["3", "4"];
  let count = 0;
  for (const p of prices) {
    cart.total += parsePrice(p);
    count += 1;
  }
  cart.items.push(name);
  console.log(\`\${cart.total} \${count} \${cart.items.length}\`);
}
`,
      "for (const p",
      "push(name);",
    );
    has(
      got,
      "function extracted(prices: Ref<string[]>, cart: Mut<Cart>, count: Mut<i64>, name: string) throws Error {",
    );
    has(got, "  extracted(prices, cart, count, name);\n  console.log");
    has(got, "\n  for (const p of prices) {\n    cart.total += parsePrice(p);");
  },
  { timeout: 120_000, leaks: false },
);

test(
  "a variable the selection moves is handed over, and a value used after it is returned",
  () => {
    const got = extracted(
      `${CART}
function main() {
  let cart = new Cart();
  cart.total = 5;
  const label = "total";
  const line = \`\${label}: \${cart.total}\`;
  const kept = keep(cart);
  console.log(line);
  console.log(kept);
}
`,
      "const line",
      "keep(cart);",
    );
    has(got, "refused: the selection declares ");
    has(
      got,
      "used after it; extracting more than one value isn't supported yet",
    );
    const one = extracted(
      `${CART}
function main() {
  let cart = new Cart();
  const kept = keep(cart);
  console.log(kept);
}
`,
      "const kept",
      "keep(cart);",
    );
    has(
      one,
      "function extracted(cart: Cart) {\n  const kept = keep(cart);\n  return kept;\n}",
    );
    has(one, "  const kept = extracted(cart);\n");
  },
  { timeout: 120_000, leaks: false },
);

test(
  "an awaiting selection is extracted into an async function that is awaited, and a caught error isn't declared",
  () => {
    const got = extracted(
      `async function later(n: i64): Promise<i64> {
  return n + 1;
}

function risky(n: i64): i64 throws Error {
  if (n < 0) throw new Error("negative");
  return n;
}

async function main() {
  const k = 2;
  const m = await later(k);
  try {
    console.log(risky(m));
  } catch (e) {
    console.log("bad");
  }
}
`,
      "const m",
      'console.log("bad");\n  }',
    );
    has(got, "async function extracted(k: i64) {");
    has(got, "  await extracted(k);\n}");
  },
  { timeout: 120_000, leaks: false },
);

test(
  "a selection that returns, uses this, or isn't in a function is refused",
  () => {
    const src = `class Counter {
  n: i64;
  constructor() {
    this.n = 0;
  }
  bump(this: Mut<this>) {
    this.n += 1;
  }
}

function pick(n: i64): i64 {
  if (n > 2) return n;
  return 0;
}

const top = 1;

function main() {
  let c = new Counter();
  c.bump();
  console.log(pick(top));
}
`;
    has(
      extracted(src, "if (n > 2)", "return n;"),
      "refused: the selection leaves with 'return'",
    );
    has(
      extracted(src, "this.n += 1", "this.n += 1;"),
      "refused: the selection uses 'this'",
    );
    has(
      extracted(src, "const top", "= 1;"),
      "refused: select whole statements inside a function or method",
    );
    assert(
      !extractable(
        src,
        src.indexOf("const top") as usize,
        (src.indexOf("= 1;") as usize) + 4,
      ),
      "a top-level statement is offered",
    );
    assert(
      extractable(
        src,
        src.indexOf("c.bump") as usize,
        (src.indexOf("c.bump") as usize) + 8,
      ),
      "a statement in main isn't offered",
    );
  },
  { timeout: 120_000, leaks: false },
);
