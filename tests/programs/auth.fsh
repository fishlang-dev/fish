// case: auth_jwt
// JSON Web Tokens: HS256 round trips with expiry, audience and issuer checked, jwt.io's token
// verified with its secret, and every way a token is refused; then RS256, ES256 and EdDSA with
// PEM keys, each refusing a tampered signature and a key of the wrong kind.
// expect: 3 1234567890 true
// expect: refused algorithm
// expect: refused signature
// expect: refused audience
// expect: refused issuer
// expect: refused expired
// expect: refused notBefore
// expect: 1234567890
// expect: refused algorithm
// expect: refused malformed
// expect: refused claims
// expect: refused claims
// expect: RS256 k
// expect: refused signature
// expect: refused key
// expect: ES256 k
// expect: refused signature
// expect: refused key
// expect: EdDSA k
// expect: refused signature
// expect: refused key
// expect: refused key
import { signJwt, verifyJwt, JwtError, type JwtAlgorithm } from "std:auth";

type Claims = { sub: string; admin: boolean };

// Keys made for this test alone with openssl genpkey; they guard nothing.
const RSA = "-----BEGIN PRIVATE KEY-----\nMIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDdJ1ZdKNPwciPg\nxRz5M6JL/94od6JuxzuLHX5vI8XZabCLFLTNuKX+A3sjGo12fkmQEVBZJzmQisZp\nsQZI3kG6Ny0jBIrU74dtKMVtqqkceBNvXOQFqvho2NelgBLskv4LV9surZr38x8C\nqgqGVvbm4bk13FUAb2w+kj3AD7BCfo2rVZ3ZPC3sSVJNZvx7asNyL+YLe4KScYN9\nAzNJTFulBIofFViwtVhls7hBNuoApyfV5qY+uB3+VM116M6o3/2B/4l0l19h8rht\nuCXvwt0WTZHFXzOsF/6v6wJxTCQxzSyYgMxviOJZ2lAReYoXx58yCJOQdPECTWYo\nZH/lU529AgMBAAECggEACYOtPAHLKG+Iqp1gUzpM868U3DHVa6WnoqMIsvhbhTB+\nV2VzJ9yXS5fTvt1gE6Z4PLn59nPxDo5h3d8vUYg6VKwWBYkm/eU2MtSLtd2fO+nQ\nkDxzVOkXmc8ma+jYJ5RlWJCVjesLHTq47VDqdgAczC8O3EnX4FZq1kBNZstl/l5F\n9xEIMovK/LZvqH0uLTRGdQTyLrwv4gMVwtzEZqFwfkJ8yFMk3wjtquStFHk91ffJ\nezNzTK1Au1CORj793w82jmpGK+SoC9cof8ieeZS9GRePUuqBWR64RzUga/JbMae9\npGjydeI9ZLlVPB/wZ98CVsjFqDj5RXPcEeEo4WBUUwKBgQD10Ex6I9TxWzrQ9eOw\nEbn2tQSy/YysJZjDnQA90GAHrYxsesAnxVHGRZo3u0mZ2t29oWP6kKM/EhQtUXv6\n7hDfgKvqcHliU01hNjG10YNP2zD8ZZPAvT5upViGMh/mpC890EGKFchdwwsksC7A\nDfFaaQhLppLxpHsHTl3udFnXswKBgQDmUW8rpWyLjxDsTn5KJ0cNimwlU+c+0qHW\nn9Dn/5amhxxRI/Qcs3oGRR0ACGrbLtrxcnwtu+xWrU326oSyIWaw5t/7+esOrAXH\n5nqQyWE4iIvoRfqMWDZ02rsyGt/eN1IugerUl+JE2nowGvRk0V6UheSAqWfU7Qp7\nBa2E0T78zwKBgQCJ8/i3o1xih7yegSDjM0+WcUjN2xYTlpYBUh9MkaETLgbc6pbk\nuwyFpZJDLMzFl9tSDT065el4AAFq3Ywi63B0vpW84Jp+4BlRMUT8sTRsoKsBO1CM\nnqhnGExyI7dbjVEl87aUdF0aodejI21ZQ3nsL34EVtuo2ZJiK0z0AkBZmQKBgQDE\n5oHAMqBlf13caA6XnpSkAt8J2n0rvC8XqXGTpXJJ0+BljfM4Rkff7F4qlQelcp1D\nJbj78FjQkUDCAySGlP+R5Q9AABzwYihfCa9m8ILpLfNOE+Vq7k8//29iGo+hDnJ3\nyCHWtjJ+4rjrP2AIgOX227DKPgnCgxQesG/zyF+tCQKBgFQnPL/3hKIldh8Y1+Ld\nPqk8BNXxDq7ZOOAhOzcLGQTmqqz+QQsFN8vjJcyjRvqlK5gqK1y4TqSJzK1B3Q0N\nHfSkq4Xlj516AdS1J/gnrP7ARwXDTQSyPZKnXDMQIaYT2F4bP1SzUl+oAt/9wuwB\nfbeGXPJ+AIOi4l51ieJMPsY2\n-----END PRIVATE KEY-----\n";
const RSA_PUB = "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA3SdWXSjT8HIj4MUc+TOi\nS//eKHeibsc7ix1+byPF2WmwixS0zbil/gN7IxqNdn5JkBFQWSc5kIrGabEGSN5B\nujctIwSK1O+HbSjFbaqpHHgTb1zkBar4aNjXpYAS7JL+C1fbLq2a9/MfAqoKhlb2\n5uG5NdxVAG9sPpI9wA+wQn6Nq1Wd2Twt7ElSTWb8e2rDci/mC3uCknGDfQMzSUxb\npQSKHxVYsLVYZbO4QTbqAKcn1eamPrgd/lTNdejOqN/9gf+JdJdfYfK4bbgl78Ld\nFk2RxV8zrBf+r+sCcUwkMc0smIDMb4jiWdpQEXmKF8efMgiTkHTxAk1mKGR/5VOd\nvQIDAQAB\n-----END PUBLIC KEY-----\n";
const EC = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg9m42V4H9l7t42BSg\n+QELAs9nQvPpAHhv6KRjtxyfJ8uhRANCAAQ+rqI+zP72xI97LhQdUYBYwmPaswoV\nia5jwmEqvzswYkUtTuZLBL9ELKrr+aqoIQarZFYsMRITrKVt3B6eGE9F\n-----END PRIVATE KEY-----\n";
const EC_PUB = "-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEPq6iPsz+9sSPey4UHVGAWMJj2rMK\nFYmuY8JhKr87MGJFLU7mSwS/RCyq6/mqqCEGq2RWLDESE6ylbdwenhhPRQ==\n-----END PUBLIC KEY-----\n";
const ED = "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEICdccPUudaLoNOVAWdQYgYsmffc2rrNob9PaP0H/D0/P\n-----END PRIVATE KEY-----\n";
const ED_PUB = "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAeEiaXeLNgqVBHsRtJxxYYAkvZnW1aFa4S/+FlU0Rpss=\n-----END PUBLIC KEY-----\n";

function show(f: () => string throws JwtError): void {
  try {
    console.log(f());
  } catch (e) {
    console.log("refused", e.code);
  }
}

function main(): void throws JwtError {
  const secret = "a-string-secret-at-least-256-bits-long";
  const t = signJwt({ sub: "1234567890", admin: true }, secret, { expiresIn: 60, audience: "app", issuer: "fish" });
  const c = verifyJwt<Claims>(t, secret, { algorithms: ["HS256"], audience: "app", issuer: "fish" });
  console.log(t.split(".").length, c.sub, c.admin);
  show(() => verifyJwt<Claims>(t, secret, { algorithms: ["HS384", "HS512"] }).sub);
  show(() => verifyJwt<Claims>(t, "another-secret", { algorithms: ["HS256"] }).sub);
  show(() => verifyJwt<Claims>(t, secret, { algorithms: ["HS256"], audience: "other" }).sub);
  show(() => verifyJwt<Claims>(t, secret, { algorithms: ["HS256"], issuer: "other" }).sub);
  const old = signJwt({ sub: "x", admin: false }, secret, { expiresIn: -10 });
  show(() => verifyJwt<Claims>(old, secret, { algorithms: ["HS256"] }).sub);
  const later = signJwt({ sub: "x", admin: false }, secret, { notBefore: 600 });
  show(() => verifyJwt<Claims>(later, secret, { algorithms: ["HS256"] }).sub);
  const known = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiYWRtaW4iOnRydWUsImlhdCI6MTUxNjIzOTAyMn0.KMUFsIDTnFmyG3nMiGM6H9FNFUROf3wh7SmqJp-QV30";
  show(() => verifyJwt<Claims>(known, secret, { algorithms: ["HS256"] }).sub);
  show(() => verifyJwt<Claims>("eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJzdWIiOiJ4In0.", secret, { algorithms: ["HS256"] }).sub);
  show(() => verifyJwt<Claims>("not.a-token", secret, { algorithms: ["HS256"] }).sub);
  show(() => String(verifyJwt<{ sub: i64 }>(known, secret, { algorithms: ["HS256"] }).sub));
  show(() => signJwt({ exp: 1 }, secret, { expiresIn: 60 }));
  const algs: JwtAlgorithm[] = ["RS256", "ES256", "EdDSA"];
  const keys = [RSA, EC, ED];
  const pubs = [RSA_PUB, EC_PUB, ED_PUB];
  for (let i: usize = 0; i < 3; i++) {
    const a = algs[i];
    const name: string = a;
    const s = signJwt({ sub: "k", admin: true }, keys[i], { alg: a });
    show(() => name + " " + verifyJwt<Claims>(s, pubs[i], { algorithms: [a] }).sub);
    show(() => verifyJwt<Claims>(s.slice(0, -4) + (s.endsWith("AAAA") ? "BBBB" : "AAAA"), pubs[i], { algorithms: [a] }).sub);
    show(() => verifyJwt<Claims>(s, pubs[(i + 1) % 3], { algorithms: [a] }).sub);
  }
  show(() => signJwt({ sub: "k" }, RSA_PUB, { alg: "RS256" }));
}
// case: auth_password
// Password hashes: argon2id made and checked, and reference hashes read back, argon2id from its
// reference implementation's tests and scrypt from Python's hashlib; a malformed hash refused.
// expect: $argon2id$v=19$m=19456,t=2,p=1$ 22 43
// expect: true false
// expect: true false false
// expect: true false
// expect: the hash isn't an argon2id or scrypt PHC string
// expect: the argon2id hash's parameters are out of range
import { hashPassword, verifyPassword, PasswordError } from "std:auth";

async function main(): Promise<void> throws PasswordError {
  const h = await hashPassword("hunter2");
  const f = h.split("$");
  console.log(h.slice(0, 31), f[4].length, f[5].length);
  const yes = await verifyPassword("hunter2", h);
  const no = await verifyPassword("hunter3", h);
  console.log(yes, no);
  const reference = "$argon2id$v=19$m=65536,t=2,p=1$c29tZXNhbHQ$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc";
  const a = await verifyPassword("password", reference);
  const b = await verifyPassword("Password", reference);
  const firstBad = "$argon2id$v=19$m=65536,t=2,p=1$c29tZXNhbHQ$DTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc";
  const firstNo = await verifyPassword("password", firstBad);
  console.log(a, b, firstNo);
  const scrypt = "$scrypt$ln=14,r=8,p=1$c2FsdHNhbHRzYWx0c2FsdA$5JKn5olKLcgKz87v9U92hFmVFTMZ+VhsM3rYatizw04";
  const c = await verifyPassword("hunter2", scrypt);
  const d = await verifyPassword("hunter", scrypt);
  console.log(c, d);
  for (const bad of ["$2b$10$abcdefghijklmnopqrstuv", "$argon2id$v=19$m=999999999,t=2,p=1$c29tZXNhbHQ$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc"]) {
    try {
      const r = await verifyPassword("x", bad);
      console.log(r);
    } catch (e) {
      console.log(e.message);
    }
  }
}

// case: auth_password_sync
// The sync forms give what the async ones give, from code with no runtime running.
// expect: $argon2id$v=19$m=19456,t=2,p=1$ 22 43
// expect: true false
// expect: true
// expect: the hash isn't an argon2id or scrypt PHC string
import { hashPasswordSync, verifyPasswordSync, PasswordError } from "std:auth";

function main(): void throws PasswordError {
  const h = hashPasswordSync("hunter2");
  const f = h.split("$");
  console.log(h.slice(0, 31), f[4].length, f[5].length);
  console.log(verifyPasswordSync("hunter2", h), verifyPasswordSync("hunter3", h));
  console.log(verifyPasswordSync("password", "$argon2id$v=19$m=65536,t=2,p=1$c29tZXNhbHQ$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc"));
  try {
    console.log(verifyPasswordSync("x", "$2b$10$abcdefghijklmnopqrstuv"));
  } catch (e) {
    console.log(e.message);
  }
}
// case: auth_middleware
// expect: 401 Bearer realm="api"
// expect: 401 Bearer realm="api", error="invalid_token"
// expect: 200 ada admin
// expect: 401 Basic realm="admin area", charset="UTF-8"
// expect: 200 bob member
// expect: 401 Basic realm="admin area", charset="UTF-8"
// expect: 401 null
// expect: 401 null
// expect: 200 svc member
// expect: 200 svc member
// expect: 200 nobody
// bearerAuth, basicAuth and apiKeyAuth put the user their verifier gives on the request, read back typed
// as req.user<User>(), and answer 401 with their challenge when there is none or it is refused.
import { apiKeyAuth, basicAuth, bearerAuth } from "std:auth";
import { testClient, type TestClient } from "std:testclient";

type Role = "admin" | "member";
type User = { name: string; roles: Role[] };

// A verifier holding what it checks against, as a class.
class Keys {
  known: string;
  constructor(known: string) { this.known = known; }
  async verifyKey(key: string): Promise<User | null> {
    if (key !== this.known) return null;
    return { name: "svc", roles: ["member"] };
  }
}

async function me(req: Request): Promise<Response> {
  const user = req.user<User>();
  if (user === null) return new Response("nobody");
  return new Response(user.name + " " + user.roles[0]);
}

async function ask(client: Ref<TestClient>, path: string, name: string, value: string): Promise<void> {
  let req = new Request("http://localhost" + path);
  if (name !== "") req.headers.set(name, value);
  const res = await client.fetch(req);
  const status = res.status;
  if (status === 401) {
    console.log(status, res.headers.get("www-authenticate"));
    return;
  }
  const body = await res.text();
  console.log(status, body);
}

async function main(): Promise<void> {
  let bearer = new Router();
  bearer.use(bearerAuth<User>({
    async verifyToken(token: string): Promise<User | null> {
      if (token !== "t0k3n") return null;
      return { name: "ada", roles: ["admin"] };
    },
  }));
  bearer.get("/me", me);
  const b = testClient(bearer);
  await ask(b, "/me", "", "");
  await ask(b, "/me", "authorization", "Bearer wrong");
  await ask(b, "/me", "authorization", "Bearer t0k3n");
  let basic = new Router();
  basic.use(basicAuth<User>({
    async verifyLogin(username: string, password: string): Promise<User | null> {
      if (username !== "bob" || password !== "secret") return null;
      return { name: "bob", roles: ["member"] };
    },
  }, { realm: "admin area" }));
  basic.get("/me", me);
  const c = testClient(basic);
  await ask(c, "/me", "", "");
  await ask(c, "/me", "authorization", "Basic Ym9iOnNlY3JldA==");
  await ask(c, "/me", "authorization", "Basic Ym9iOndyb25n");
  let keyed = new Router();
  keyed.use(apiKeyAuth<User>(new Keys("k1"), { query: "key" }));
  keyed.get("/me", me);
  const k = testClient(keyed);
  await ask(k, "/me", "", "");
  await ask(k, "/me", "x-api-key", "wrong");
  await ask(k, "/me", "x-api-key", "k1");
  await ask(k, "/me?key=k1", "", "");
  let open = new Router();
  open.get("/me", me);
  const o = testClient(open);
  await ask(o, "/me", "", "");
}
// case: auth_roles
// expect: true false true false
// expect: 200 stats
// expect: 403 Forbidden
// expect: 401 Unauthorized
// expect: 200 deleted
// expect: 403 Forbidden
// expect: 200 read
// expect: 401 Unauthorized
// requireRole lets through a user holding one of the roles and Permissions.require a user whose
// roles grant the action: no user is a 401 and one without the role or grant a 403. Roles and
// actions are literal unions, so the grants and checks are typed.
import { bearerAuth, requireRole, Permissions } from "std:auth";
import { testClient, type TestClient } from "std:testclient";

type Role = "admin" | "editor" | "viewer";
type Action = "read" | "write" | "delete";
type User = { name: string; roles: Role[] };

class Tokens {
  async verifyToken(token: string): Promise<User | null> {
    if (token === "a") return { name: "ann", roles: ["admin"] };
    if (token === "e") return { name: "eve", roles: ["viewer", "editor"] };
    return null;
  }
}

async function ask(client: Ref<TestClient>, method: string, path: string, token: string): Promise<void> {
  let req = new Request("http://localhost" + path, { method });
  if (token !== "") req.headers.set("authorization", "Bearer " + token);
  const res = await client.fetch(req);
  const status = res.status;
  const body = await res.text();
  console.log(status, body.trim());
}

async function main(): Promise<void> {
  const policy = new Permissions<Role, Action>({ admin: ["read", "write", "delete"], editor: ["read", "write"], viewer: ["read"] });
  const eve: User = { name: "eve", roles: ["viewer", "editor"] };
  const vic: User = { name: "vic", roles: ["viewer"] };
  console.log(policy.can(eve.clone(), "write"), policy.can(eve.clone(), "delete"), policy.can(vic.clone(), "read"), policy.can(vic.clone(), "write"));
  let admin = new Router();
  admin.use(requireRole<Role>(["admin"]));
  admin.get("/stats", async (_req) => new Response("stats"));
  let posts = new Router();
  posts.use(policy.require("delete"));
  posts.delete("/1", async (_req) => new Response("deleted"));
  let app = new Router();
  app.use(bearerAuth<User>(new Tokens()));
  app.route("/admin", admin);
  app.route("/posts", posts);
  const client = testClient(app);
  await ask(client, "GET", "/admin/stats", "a");
  await ask(client, "GET", "/admin/stats", "e");
  await ask(client, "GET", "/admin/stats", "");
  await ask(client, "DELETE", "/posts/1", "a");
  await ask(client, "DELETE", "/posts/1", "e");
  let open = new Router();
  let reads = new Router();
  reads.use(policy.require("read"));
  reads.get("/", async (_req) => new Response("read"));
  let guarded = new Router();
  guarded.use(bearerAuth<User>(new Tokens()));
  guarded.route("/", reads);
  const g = testClient(guarded);
  await ask(g, "GET", "/", "e");
  let bare = new Router();
  bare.use(requireRole<Role>(["viewer"]));
  bare.get("/", async (_req) => new Response("bare"));
  open.route("/", bare);
  const o = testClient(open);
  await ask(o, "GET", "/", "");
}
// case: auth_roles_typo
// error: adnim
// A role outside the union is a compile error.
import { requireRole } from "std:auth";
type Role = "admin" | "viewer";
function main() {
  let app = new Router();
  app.use(requireRole<Role>(["adnim"]));
}
// case: auth_totp
// expect: 94287082 07081804 89005924 65353130
// expect: 46119246 90693936
// expect: 287082
// expect: 33 33 null
// expect: null null
// expect: otpauth://totp/Acme%20Co:ada%40example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Acme%20Co&algorithm=SHA1&digits=6&period=30
// expect: 32 true
// expect: the TOTP secret isn't base32: '!' isn't one of A-Z and 2-7
// expect: the TOTP secret is shorter than the 80 bits RFC 4226 requires
// expect: a TOTP code has 6 to 10 digits, not 4
// totp gives RFC 6238's codes, verifyTotp accepts one within the window once, and totpUri gives
// the URI an authenticator app enrolls from.
import { totp, totpSecret, totpUri, verifyTotp, TotpError } from "std:auth";

const SHA1 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
const SHA256 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA";
const SHA512 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA";

function main(): void throws TotpError {
  console.log(totp(SHA1, { at: 59000, digits: 8 }), totp(SHA1, { at: 1111111109000, digits: 8 }), totp(SHA1, { at: 1234567890000, digits: 8 }), totp(SHA1, { at: 20000000000000, digits: 8 }));
  console.log(totp(SHA256, { at: 59000, digits: 8, algorithm: "sha256" }), totp(SHA512, { at: 59000, digits: 8, algorithm: "sha512" }));
  console.log(totp("gezd gnbv gy3t qojq gezd gnbv gy3t qojq", { at: 59000 }));
  const code = totp(SHA1, { at: 1000000 });
  console.log(verifyTotp(SHA1, code, { at: 1000000 }), verifyTotp(SHA1, code, { at: 1030000 }), verifyTotp(SHA1, code, { at: 1060000 }));
  console.log(verifyTotp(SHA1, code, { at: 1000000, after: 33 }), verifyTotp(SHA1, "12345", { at: 1000000 }));
  console.log(totpUri(SHA1, { issuer: "Acme Co", account: "ada@example.com" }));
  const fresh = totpSecret();
  console.log(fresh.length, verifyTotp(fresh, totp(fresh)) !== null);
  try { totp("not base32!"); } catch (e) { console.log(e.message); }
  try { totp("GEZDGNBV"); } catch (e) { console.log(e.message); }
  try { totp(SHA1, { digits: 4 }); } catch (e) { console.log(e.message); }
}

// case: auth_jwk_to_pem
// expect: -----BEGIN PUBLIC KEY-----
// expect: MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAuDBRhn9uUclVYvy0Lygq
// expect: ATvlbVhWKVYybdK4UAgT3ixB1JEMqQ65PHaLSXPDTRGllHHlhitCCGQz64Mz2KFD
// expect: JQ00BzWeq/NvrrM5xmqehLbgkr7CIQQQYJk9FtSw7kS6Wt5wqGePlcGMDf0QjMSL
// expect: fCCo7nEQN4UrXFb2JCREDRVXe6vvqMIgq7fA1y4f8N0PqwGxlQI+ZNQx7Tau2/o9
// expect: si3Z5BJGhWvbTRXienHeIfRuZeODSfZAESIWAW6+7oLjUyNgaJqCdMm4LKrYslG+
// expect: eTPa+IQfnoZnbT7zb82FqqL3MHsXcxv7mjm/Z02sSzNcX8IaQYiN4aEsUkTqVu3K
// expect: hQIDAQAB
// expect: -----END PUBLIC KEY-----
// expect: true
// expect: the JWK is kty RSA, EC on P-256 or OKP on Ed25519, not EC on P-384
// A JWK's public key as PEM, as openssl writes the same RSA key, and an EC key's survives the
// round trip through std:crypto's JWK export.
import { jwkToPem, JwkError } from "std:auth";
import { generateKeyPairSync } from "std:crypto";
function main(): void throws JwkError {
  console.log(jwkToPem({ kty: "RSA", n: "uDBRhn9uUclVYvy0LygqATvlbVhWKVYybdK4UAgT3ixB1JEMqQ65PHaLSXPDTRGllHHlhitCCGQz64Mz2KFDJQ00BzWeq_NvrrM5xmqehLbgkr7CIQQQYJk9FtSw7kS6Wt5wqGePlcGMDf0QjMSLfCCo7nEQN4UrXFb2JCREDRVXe6vvqMIgq7fA1y4f8N0PqwGxlQI-ZNQx7Tau2_o9si3Z5BJGhWvbTRXienHeIfRuZeODSfZAESIWAW6-7oLjUyNgaJqCdMm4LKrYslG-eTPa-IQfnoZnbT7zb82FqqL3MHsXcxv7mjm_Z02sSzNcX8IaQYiN4aEsUkTqVu3KhQ", e: "AQAB" }).trimEnd());
  const ec = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const jwk = ec.publicKey.export({ format: "jwk" });
  const pem = jwkToPem({ kty: "EC", crv: "P-256", x: jwk.x.clone(), y: jwk.y!.clone() });
  console.log(pem === ec.publicKey.export({ format: "pem" }));
  try {
    jwkToPem({ kty: "EC", crv: "P-384", x: "AA", y: "AA" });
  } catch (e) {
    console.log(e.message);
  }
}

// case: auth_signed_token
// expect: ada 2
// expect: signature signature signature
// expect: malformed malformed payload
// expect: key ttl
// expect: true
// expect: expired
// signToken makes a URL-safe token verifyToken reads back for the same secret and purpose until
// it expires, refusing one changed, signed elsewhere, made for another purpose or expired.
import { signToken, verifyToken, TokenError } from "std:auth";

type Reset = { user: string; n: i64 };
const SECRET = "0123456789abcdef0123";

function code(run: () => void throws TokenError): string {
  try {
    run();
  } catch (e) {
    return e.code;
  }
  return "accepted";
}

function checks(): void throws TokenError {
  const t = signToken<Reset>({ user: "ada", n: 2 }, { secret: SECRET, ttl: 600, purpose: "reset" });
  const r = verifyToken<Reset>(t, { secret: SECRET, purpose: "reset" });
  console.log(r.user, r.n);
  const flipped = (t[3] === "A" ? "B" : "A");
  console.log(
    code(() => { verifyToken<Reset>(t.clone(), { secret: SECRET, purpose: "confirm" }); }),
    code(() => { verifyToken<Reset>(t.clone(), { secret: "0123456789abcdef0124", purpose: "reset" }); }),
    code(() => { verifyToken<Reset>(t.slice(0, 3) + flipped + t.slice(4), { secret: SECRET, purpose: "reset" }); }),
  );
  console.log(
    code(() => { verifyToken<Reset>("nope", { secret: SECRET }); }),
    code(() => { verifyToken<Reset>(t.clone() + "x", { secret: SECRET, purpose: "reset" }); }),
    code(() => { verifyToken<string>(t.clone(), { secret: SECRET, purpose: "reset" }); }),
  );
  console.log(
    code(() => { signToken<Reset>({ user: "ada", n: 2 }, { secret: "short", ttl: 5 }); }),
    code(() => { signToken<Reset>({ user: "ada", n: 2 }, { secret: SECRET, ttl: 0 }); }),
  );
  console.log(/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}$/.test(t));
}

function briefly(): string throws TokenError {
  return signToken<string>("x", { secret: SECRET, ttl: 1 });
}

async function main(): Promise<void> throws TokenError {
  checks();
  const short = briefly();
  await sleep(1100);
  console.log(code(() => { verifyToken<string>(short.clone(), { secret: SECRET }); }));
}

// case: auth_jwt_negative_rules
// expect: crit malformed
// expect: exp claims
// expect: aud audience
// expect: verify empty key
// expect: sign empty key
// expect: scrypt the scrypt hash's parameters are out of range
// expect: rsa the JWK's RSA key has under 2048 bits
// Negative verifyJwt / signJwt rules (critical header extension, non-numeric exp, wrong aud
// array, empty keys), scrypt parameter limit checks, and RSA JWK minimum key-size checks.
import { signJwt, verifyJwt, verifyPasswordSync, jwkToPem, JwtError } from "std:auth";
import { createHmac } from "std:crypto";

function b64url(text: string): string {
  return Buffer.from(text).toString("base64url");
}

function hs256Token(headerJson: string, payloadJson: string, secret: string): string {
  const head = b64url(headerJson);
  const body = b64url(payloadJson);
  const sig = createHmac("sha256", secret).update(head + "." + body).digest("base64url");
  return head + "." + body + "." + sig;
}

function check(label: string, run: () => void throws JwtError): void {
  try {
    run();
    console.log(label, "accepted");
  } catch (e) {
    console.log(label, e.code);
  }
}

function main(): void throws JwtError {
  const secret = "a-string-secret-at-least-256-bits-long";
  const critTok = hs256Token('{"alg":"HS256","typ":"JWT","crit":["exp"]}', '{"sub":"u1"}', secret);
  check("crit", () => { verifyJwt<{ sub: string }>(critTok.clone(), secret, { algorithms: ["HS256"] }); });
  const badExpTok = hs256Token('{"alg":"HS256","typ":"JWT"}', '{"sub":"u1","exp":"soon"}', secret);
  check("exp", () => { verifyJwt<{ sub: string }>(badExpTok.clone(), secret, { algorithms: ["HS256"] }); });
  const audArrTok = hs256Token('{"alg":"HS256","typ":"JWT"}', '{"sub":"u1","aud":["a","b"]}', secret);
  check("aud", () => { verifyJwt<{ sub: string }>(audArrTok.clone(), secret, { algorithms: ["HS256"], audience: "c" }); });
  const good = signJwt({ sub: "u1" }, secret);
  check("verify empty", () => { verifyJwt<{ sub: string }>(good.clone(), "", { algorithms: ["HS256"] }); });
  check("sign empty", () => { signJwt({ sub: "u1" }, ""); });
  try {
    verifyPasswordSync("hunter2", "$scrypt$ln=25,r=8,p=1$c2FsdHNhbHRzYWx0c2FsdA$5JKn5olKLcgKz87v9U92hFmVFTMZ+VhsM3rYatizw04");
    console.log("scrypt accepted");
  } catch (e) {
    console.log("scrypt", e.message);
  }
  try {
    jwkToPem({ kty: "RSA", n: "AAAA", e: "AQAB" });
    console.log("rsa accepted");
  } catch (e) {
    console.log("rsa", e.message);
  }
}
// case: auth_missing_iss_and_wrong_scheme
// verifyJwt refuses a token with no iss claim when issuer is required, bearerAuth refuses Basic,
// and basicAuth refuses Bearer.
// expect: missing-iss issuer
// expect: bearer-on-basic 401 true
// expect: basic-on-bearer 401 true
import { basicAuth, bearerAuth, signJwt, verifyJwt, JwtError } from "std:auth";
import { testClient } from "std:testclient";

type User = { name: string };

async function main(): Promise<void> throws JwtError {
  const secret = "a-string-secret-at-least-256-bits-long";
  const noIss = signJwt({ sub: "u1" }, secret);
  try {
    verifyJwt<{ sub: string }>(noIss, secret, { algorithms: ["HS256"], issuer: "expected" });
    console.log("missing-iss accepted");
  } catch (e) {
    console.log("missing-iss", e.code);
  }

  let bearer = new Router();
  bearer.use(bearerAuth<User>({
    async verifyToken(_t: string): Promise<User | null> { return { name: "ok" }; },
  }));
  bearer.get("/me", async (_req) => new Response("ok"));
  let r1 = new Request("http://localhost/me");
  r1.headers.set("authorization", "Basic Ym9iOnNlY3JldA==");
  const bc = testClient(bearer);
  const res1 = await bc.fetch(r1);
  console.log("bearer-on-basic", res1.status, (res1.headers.get("www-authenticate") ?? "").startsWith("Bearer "));

  let basic = new Router();
  basic.use(basicAuth<User>({
    async verifyLogin(_u: string, _p: string): Promise<User | null> { return { name: "ok" }; },
  }));
  basic.get("/me", async (_req) => new Response("ok"));
  let r2 = new Request("http://localhost/me");
  r2.headers.set("authorization", "Bearer t0k3n");
  const cc = testClient(basic);
  const res2 = await cc.fetch(r2);
  console.log("basic-on-bearer", res2.status, (res2.headers.get("www-authenticate") ?? "").startsWith("Basic "));
}
