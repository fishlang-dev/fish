// Package-to-std codemod rewriting during `fishc port --skeleton`, plus fallback std replacement
// comments for std-covered packages without call-level rules and normal external-package comments
// for third-party packages.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { parse } from "../../src/parser.fsh";
import { formatPort, skeleton } from "../../src/port.fsh";
import { migratePackages } from "../../src/port_std.fsh";
import { fishc, removed, root, scratch, type Ran } from "./support.fsh";

function runMigrate(src: string): { text: string; count: usize; guided: usize } {
  try {
    let ids: { last: usize } = { last: 0 };
    return migratePackages(src, parse(src, ids));
  } catch (e) {
    assert(false, `runMigrate parse failed: ${e.message}`);
    return { text: src, count: 0, guided: 0 };
  }
}

function checkedAsProgram(dir: string, name: string): Ran {
  const program = join(dir, `${name.slice(0, -4)}_main.fsh`);
  try {
    writeFileSync(
      program,
      `${readFileSync(join(dir, name), "utf8")}\nfunction main() {\n}\n`,
    );
  } catch (e) {
    assert(false, `can't write ${program}: ${e.message}`);
  }
  return fishc(root(), ["check", program]);
}

test("uuid, ulid, dotenv, marked, text and encoding codemods rewrite cleanly and check", () => {
  const dir = scratch("port-std-clean-");
  try {
    const src = `import { v4 as uuidv4, v7 } from "uuid";
import { ulid, decodeTime } from "ulid";
import dotenv from "dotenv";
import { marked } from "marked";
import slugify from "slugify";
import escapeHtml from "escape-html";
import bs58 from "bs58";

dotenv.config();

export function makeId(): string {
  return uuidv4();
}

export function makeSortableId(): string {
  return v7();
}

export function makeUlid(): string {
  return ulid();
}

export function parseEnv(text: string): Map<string, string> {
  return dotenv.parse(text);
}

export function render(md: string): string {
  return marked.parse(md);
}

export function cleanLabel(text: string): string {
  return escapeHtml(slugify(text));
}

export function encodeBytes(bytes: u8[]): string {
  return bs58.encode(bytes);
}
`;
    writeFileSync(join(dir, "clean.ts"), src);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "clean.fsh"), "utf8");
    assert(!out.includes(`from "uuid"`), out);
    assert(out.includes("crypto.randomUUID()"), out);
    assert(out.includes("crypto.randomUUIDv7()"), out);
    assert(out.includes(`import { ulid } from "std:ulid";`), out);
    assert(out.includes(`import { parseDotenv } from "std:env";`), out);
    assert(out.includes("parseDotenv(text)"), out);
    assert(out.includes("loadEnv<T>()"), out);
    assert(out.includes(`import { markdownToHtml } from "std:markdown";`), out);
    assert(out.includes("markdownToHtml(md)"), out);
    // Multiple text packages merge into a single sorted std:text import.
    assert(out.includes(`import { escapeHtml, slugify } from "std:text";`), out);
    assert(out.includes(`import { toBase58 } from "std:encoding";`), out);
    assert(out.includes("toBase58(bytes)"), out);
    assert(!out.includes("install it with npm"), out);
    const checked = checkedAsProgram(dir, "clean.fsh");
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `test throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("jsonwebtoken, bcryptjs, argon2, axios and node-fetch codemods rewrite calls and mark unmapped ones", () => {
  const jwtSrc = `import jwt from "jsonwebtoken";

export function makeToken(secret: string): string {
  return jwt.sign({ sub: "1" }, secret);
}

export function checkToken(token: string, secret: string) {
  return jwt.verify(token, secret);
}

export function inspectToken(token: string) {
  return jwt.decode(token);
}
`;
  const jwtRes = runMigrate(jwtSrc);
  assert(
    jwtRes.text.includes(`import { signJwt, verifyJwt } from "std:auth";`),
    jwtRes.text,
  );
  assert(jwtRes.text.includes(`signJwt({ sub: "1" }, secret)`), jwtRes.text);
  assert(
    jwtRes.text.includes(
      `verifyJwt(token, secret, { algorithms: ["HS256"] }) /* fish: review */`,
    ),
    jwtRes.text,
  );
  assert(
    jwtRes.text.includes("// port: review: jsonwebtoken.decode"),
    jwtRes.text,
  );

  const authSrc = `import bcrypt from "bcryptjs";
import argon2 from "argon2";

export async function hashBcrypt(pw: string): Promise<string> {
  return await bcrypt.hash(pw, 10);
}

export async function checkBcrypt(pw: string, h: string): Promise<boolean> {
  return await bcrypt.compare(pw, h);
}

export async function makeSalt(): Promise<string> {
  return await bcrypt.genSalt(10);
}

export async function hashArgon(pw: string): Promise<string> {
  return await argon2.hash(pw);
}

export async function checkArgon(h: string, pw: string): Promise<boolean> {
  return await argon2.verify(h, pw);
}
`;
  const authRes = runMigrate(authSrc);
  assert(!authRes.text.includes(`from "bcryptjs"`), authRes.text);
  assert(
    authRes.text.includes(
      `Bun.password.hash(pw, { algorithm: "bcrypt", cost: 10 })`,
    ),
    authRes.text,
  );
  assert(authRes.text.includes(`Bun.password.verify(pw, h)`), authRes.text);
  assert(authRes.text.includes("// port: review: bcryptjs.genSalt"), authRes.text);
  assert(
    authRes.text.includes(
      `import { hashPassword, verifyPassword } from "std:auth";`,
    ),
    authRes.text,
  );
  assert(authRes.text.includes(`hashPassword(pw)`), authRes.text);
  // argon2.verify(hash, plain) swaps argument order for std:auth verifyPassword(password, hash).
  assert(authRes.text.includes(`verifyPassword(pw, h)`), authRes.text);

  const httpSrc = `import nodeFetch from "node-fetch";
import axios from "axios";

export async function rawGet(url: string) {
  return await nodeFetch(url);
}

export async function fetchItem(url: string) {
  return await axios.get(url);
}

export async function createItem(url: string, body: string) {
  return await axios.post(url, body);
}

export function makeClient() {
  return axios.create({ baseURL: "https://example.com" });
}
`;
  const httpRes = runMigrate(httpSrc);
  assert(
    !httpRes.text.includes(`from "node-fetch"`) &&
      !httpRes.text.includes(`from "axios"`),
    httpRes.text,
  );
  assert(httpRes.text.includes("await fetch(url)"), httpRes.text);
  assert(
    httpRes.text.includes(
      `fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) })`,
    ),
    httpRes.text,
  );
  assert(httpRes.text.includes("// port: review: axios.create"), httpRes.text);
});

test("pg, better-sqlite3 and ioredis codemods rewrite connections and mark unmapped APIs", () => {
  const dbSrc = `import { Pool, Client } from "pg";
import Database from "better-sqlite3";
import Redis from "ioredis";

export async function openPg(url: string): Promise<void> {
  const pool = new Pool({ connectionString: url });
  await pool.end();
}

export function openClient(url: string) {
  return new Client({ connectionString: url });
}

export async function openSqlite(path: string) {
  return new Database(path);
}

export function openRedis(url: string) {
  return new Redis(url);
}
`;
  const res = runMigrate(dbSrc);
  assert(res.text.includes(`import { Pool } from "std:postgres";`), res.text);
  assert(res.text.includes(`await Pool.connect(url)`), res.text);
  assert(res.text.includes(`await pool.close();`), res.text);
  assert(res.text.includes("// port: review: pg.Client"), res.text);
  assert(res.text.includes(`import { Database } from "std:sqlite";`), res.text);
  assert(res.text.includes(`await Database.open(path)`), res.text);
  assert(
    res.text.includes(`import { createClient } from "std:redis";`),
    res.text,
  );
  assert(res.text.includes(`createClient({ url: url })`), res.text);
});

test("end-to-end skeleton preserves review markers on unmapped calls and comments uncodemodded std packages with their std module", () => {
  const dir = scratch("port-std-e2e-");
  try {
    // 1. Package with codemod rules + an unmapped call (uuid.v5).
    writeFileSync(
      join(dir, "mixed.ts"),
      `import { v4, v5 } from "uuid";

export function good(): string {
  return v4();
}

export function unmapped(ns: string): string {
  return v5("hello", ns);
}
`,
    );
    // 2. Packages in src/deps.fsh replaced by std without call-level codemods yet.
    writeFileSync(
      join(dir, "std_fallback.ts"),
      `import { Kafka } from "kafkajs";
import { MongoClient } from "mongodb";
import "dotenv/config";

export function info(): string {
  return "ok";
}
`,
    );
    // 3. Third-party package NOT replaced by std.
    writeFileSync(
      join(dir, "third_party.ts"),
      `import { widget } from "some-unmapped-third-party-pkg";

export function useWidget(): string {
  return "ok";
}
`,
    );

    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 3, report);
    for (const s of p.skeletons)
      assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);

    const mixed = readFileSync(join(dir, "mixed.fsh"), "utf8");
    assert(mixed.includes("return crypto.randomUUID();"), mixed);
    assert(mixed.includes("// port: review: uuid.v5"), mixed);
    assert(!mixed.includes("install it with npm"), mixed);

    const fallback = readFileSync(join(dir, "std_fallback.fsh"), "utf8");
    assert(
      fallback.includes("// port: replaced by std: std:kafka's Kafka"),
      fallback,
    );
    assert(
      fallback.includes("// port: replaced by std: std:mongodb's MongoClient"),
      fallback,
    );
    assert(fallback.includes(`// port: dotenv/config removed`), fallback);
    assert(!fallback.includes("install it with npm"), fallback);

    const third = readFileSync(join(dir, "third_party.fsh"), "utf8");
    assert(
      third.includes("can't find the package 'some-unmapped-third-party-pkg'") &&
        third.includes("install it with npm"),
      third,
    );

    for (const name of ["mixed.fsh", "std_fallback.fsh", "third_party.fsh"]) {
      const checked = checkedAsProgram(dir, name);
      assert(checked.code === 0, `${name}: ${checked.err}`);
    }
  } catch (e) {
    assert(false, `e2e test throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("shadowed locals, type-only imports, generic type args and nested calls in options/unmapped calls", () => {
  // 1. Shadowed parameter and local variable must not be rewritten as imported package calls.
  const shadowSrc = `import { v4 } from "uuid";

export function useReal(): string {
  return v4();
}

export function useParam(v4: () => string): string {
  return v4();
}

export function useLocal(): string {
  const v4 = () => "local";
  return v4();
}
`;
  const shadowRes = runMigrate(shadowSrc);
  assert(
    shadowRes.text.includes("export function useReal(): string {\n  return crypto.randomUUID();\n}"),
    shadowRes.text,
  );
  assert(
    shadowRes.text.includes("export function useParam(v4: () => string): string {\n  return v4();\n}"),
    shadowRes.text,
  );
  assert(
    shadowRes.text.includes('const v4 = () => "local";\n  return v4();'),
    shadowRes.text,
  );

  // 2. Unmapped `import type` alongside a value import from the same package is commented with
  // the std replacement rather than silently deleted, and type-only bindings never rewrite calls.
  const typeOnlySrc = `import { Pool } from "pg";
import type { PoolConfig } from "pg";

export async function connect(url: string): Promise<Pool> {
  return new Pool({ connectionString: url });
}

export function keepType(cfg: PoolConfig): PoolConfig {
  return cfg;
}
`;
  const typeOnlyRes = runMigrate(typeOnlySrc);
  assert(
    typeOnlyRes.text.includes(`import { Pool } from "std:postgres";`),
    typeOnlyRes.text,
  );
  assert(
    typeOnlyRes.text.includes(
      `// port: replaced by std: the postgres module's Pool\n// import type { PoolConfig } from "pg";`,
    ),
    typeOnlyRes.text,
  );

  // 3. Generic type arguments are preserved on both type annotations and `new`, and aliased
  // class imports (like `import Big from "big.js"`) rename type annotations cleanly.
  const genericSrc = `import { LRUCache } from "lru-cache";
import Big from "big.js";

export function makeCache(): LRUCache<string, Big> {
  return new LRUCache<string, Big>({ max: 100 });
}

export function price(x: Big): Big {
  return new Big(x);
}
`;
  const genericRes = runMigrate(genericSrc);
  assert(
    genericRes.text.includes(`import { Cache } from "std:cache";`),
    genericRes.text,
  );
  assert(
    genericRes.text.includes(`import { Decimal } from "std:decimal";`),
    genericRes.text,
  );
  assert(
    genericRes.text.includes(`export function makeCache(): Cache<string, Decimal>`),
    genericRes.text,
  );
  assert(
    genericRes.text.includes(`return new Cache<string, Decimal>({ max: 100 });`),
    genericRes.text,
  );
  assert(
    genericRes.text.includes(`export function price(x: Decimal): Decimal`),
    genericRes.text,
  );
  assert(genericRes.text.includes(`return new Decimal(x);`), genericRes.text);

  // 4. Nested package calls inside option objects (`new Pool({ connectionString: ... })`) and
  // inside unmapped calls (`v5(v4(), ns)`) are rewritten cleanly once.
  const nestedSrc = `import { Pool } from "pg";
import { v4, v5 } from "uuid";
import slugify from "slugify";

export async function connectTagged(): Promise<Pool> {
  return new Pool({ connectionString: slugify("my db") });
}

export function nestedUnmapped(ns: string): string {
  return v5(v4(), ns);
}
`;
  const nestedRes = runMigrate(nestedSrc);
  assert(
    nestedRes.text.includes(`import { Pool } from "std:postgres";`),
    nestedRes.text,
  );
  assert(
    nestedRes.text.includes(`import { slugify } from "std:text";`),
    nestedRes.text,
  );
  assert(
    nestedRes.text.includes(`await Pool.connect(slugify("my db"))`),
    nestedRes.text,
  );
  assert(
    nestedRes.text.includes(`// port: review: uuid.v5`),
    nestedRes.text,
  );
  assert(
    nestedRes.text.includes(`return v5(crypto.randomUUID(), ns);`),
    nestedRes.text,
  );
});
