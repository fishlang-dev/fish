// Bun.password: argon2id and bcrypt hashing and verification, sync and async.
import { password } from "../../src/std/modules/bun-password.fsh";
import { hashPasswordSync, verifyPasswordSync } from "std:auth";

test("argon2id hashSync and verifySync with default and custom options", () => {
  const h = password.hashSync("hunter2");
  assert(
    h.startsWith("$argon2id$v=19$m=65536,t=2,p=1$"),
    `unexpected default argon2id prefix: ${h}`,
  );
  const parts = h.split("$");
  assert(parts.length === 6, `expected 6 PHC parts, got ${parts.length}`);
  assert(parts[4].length === 22, `expected 22-char salt, got ${parts[4].length}`);
  assert(parts[5].length === 43, `expected 43-char digest, got ${parts[5].length}`);
  assert(password.verifySync("hunter2", h), "correct password must verify");
  assert(!password.verifySync("hunter3", h), "wrong password must fail");
  assert(
    password.verifySync("hunter2", h, "argon2id"),
    "explicit argon2id algorithm must verify",
  );
  assert(
    !password.verifySync("hunter2", h, "bcrypt"),
    "mismatched bcrypt algorithm must return false",
  );

  // Random salts produce distinct hashes for the same password.
  const h2 = password.hashSync("hunter2", "argon2id");
  assert(h !== h2, "two hashes of the same password must differ");
  assert(password.verifySync("hunter2", h2), "second hash must verify");

  // Custom memoryCost and timeCost.
  const custom = password.hashSync("secret-pw", {
    algorithm: "argon2id",
    memoryCost: 4096,
    timeCost: 3,
  });
  assert(
    custom.startsWith("$argon2id$v=19$m=4096,t=3,p=1$"),
    `unexpected custom argon2id prefix: ${custom}`,
  );
  assert(password.verifySync("secret-pw", custom), "custom hash must verify");
  assert(!password.verifySync("wrong", custom), "wrong password must fail");

  // Interoperability with std:auth.
  let authHash = "";
  let authOk = false;
  try {
    authHash = hashPasswordSync("interop-pw");
    authOk = verifyPasswordSync("secret-pw", custom);
  } catch (e) {
    assert(false, `std:auth failed: ${e.message}`);
  }
  assert(
    password.verifySync("interop-pw", authHash),
    "Bun.password must verify std:auth argon2id hash",
  );
  assert(authOk, "std:auth must verify Bun.password argon2id hash");

  // Reference argon2id vector.
  const refVec =
    "$argon2id$v=19$m=65536,t=2,p=1$c29tZXNhbHQ$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc";
  assert(password.verifySync("password", refVec), "reference vector must match");
  assert(
    !password.verifySync("Password", refVec),
    "wrong case must not match reference vector",
  );

  // Byte-array password input.
  const pwBytes = new TextEncoder().encode("byte-secret");
  const bh = password.hashSync(pwBytes, {
    algorithm: "argon2id",
    memoryCost: 4096,
    timeCost: 1,
  });
  assert(password.verifySync("byte-secret", bh), "string matches u8[] hash");
  assert(
    password.verifySync(new TextEncoder().encode("byte-secret"), bh),
    "u8[] matches u8[] hash",
  );
});

test("argon2id async hash and verify", async () => {
  const h = await password.hash("async-argon", {
    algorithm: "argon2id",
    memoryCost: 4096,
    timeCost: 2,
  });
  assert(
    h.startsWith("$argon2id$v=19$m=4096,t=2,p=1$"),
    `unexpected async argon2id hash: ${h}`,
  );
  assert(await password.verify("async-argon", h), "async verify must pass");
  assert(
    !(await password.verify("wrong-argon", h)),
    "async verify wrong password must fail",
  );
});

test("bcrypt hashSync and verifySync including OpenBSD and Bun test vectors", () => {
  // Known OpenBSD $2a$ test vectors.
  assert(
    password.verifySync(
      "",
      "$2a$06$DCq7YPn5Rq63x1Lad4cll.TV4S6ytwfsfvkgY8jIucDrjc8deX1s.",
    ),
    "OpenBSD empty password vector",
  );
  assert(
    password.verifySync(
      "a",
      "$2a$06$m0CrhHm10qJ3lXRY.5zDGO3rS2KdeeWLuGmsfGlMfOxih58VYVfxe",
    ),
    "OpenBSD 'a' vector",
  );
  assert(
    password.verifySync(
      "abc",
      "$2a$06$If6bvum7DFjUnE9p2uDeDu0YHzrHM6tf.iqN8.yx.jNN1ILEf7h0i",
    ),
    "OpenBSD 'abc' vector",
  );
  assert(
    password.verifySync(
      "abcdefghijklmnopqrstuvwxyz",
      "$2a$06$.rCVZVOThsIa97pEDOxvGuRRgzG64bvtJ0938xuqzv18d3ZpQhstC",
    ),
    "OpenBSD alphabet vector",
  );
  assert(
    password.verifySync(
      "~!@#$%^&*()      ~!@#$%^&*()PNBFRD",
      "$2a$06$fPIsBO8qRqkjj273rfaOI.HtSV9jLDpTbZn782DC6/t7qT67P6FfO",
    ),
    "OpenBSD punctuation vector",
  );

  // Known Bun 1.4.3 $2b$ test vectors.
  assert(
    password.verifySync(
      "hello",
      "$2b$04$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
    ),
    "Bun $2b$ 'hello' vector",
  );
  assert(
    !password.verifySync(
      "hellp",
      "$2b$04$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
    ),
    "Bun $2b$ wrong password",
  );

  // $2y$ prefix compatibility (identical algorithm to $2b$).
  assert(
    password.verifySync(
      "hello",
      "$2y$04$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
    ),
    "$2y$ prefix must verify",
  );

  // Generated $2b$ hash with default cost (10) and custom cost (4).
  const hDefault = password.hashSync("my-bcrypt-pw", "bcrypt");
  assert(
    hDefault.startsWith("$2b$10$") && hDefault.length === 60,
    `unexpected default bcrypt hash: ${hDefault}`,
  );
  assert(
    password.verifySync("my-bcrypt-pw", hDefault),
    "default bcrypt hash must verify",
  );
  assert(
    password.verifySync("my-bcrypt-pw", hDefault, "bcrypt"),
    "explicit bcrypt algorithm must verify",
  );
  assert(
    !password.verifySync("my-bcrypt-pw", hDefault, "argon2id"),
    "mismatched argon2id algorithm must return false",
  );
  assert(
    !password.verifySync("other", hDefault),
    "wrong password for bcrypt must fail",
  );

  const hCost4 = password.hashSync("fast-bcrypt", {
    algorithm: "bcrypt",
    cost: 4,
  });
  assert(
    hCost4.startsWith("$2b$04$") && hCost4.length === 60,
    `unexpected cost-4 bcrypt hash: ${hCost4}`,
  );
  assert(password.verifySync("fast-bcrypt", hCost4), "cost-4 hash must verify");

  // 72-byte truncation per bcrypt spec.
  const p72 = "a".repeat(72);
  const p73 = p72 + "EXTRA";
  const p72Diff = "a".repeat(71) + "b";
  const h72 = password.hashSync(p72, { algorithm: "bcrypt", cost: 4 });
  assert(password.verifySync(p72, h72), "72-byte password must verify");
  assert(
    password.verifySync(p73, h72),
    "bytes past 72 must be truncated per bcrypt spec",
  );
  assert(
    !password.verifySync(p72Diff, h72),
    "72nd byte difference must not verify",
  );
});

test("bcrypt async hash and verify", async () => {
  const h = await password.hash("async-bcrypt", {
    algorithm: "bcrypt",
    cost: 4,
  });
  assert(
    h.startsWith("$2b$04$") && h.length === 60,
    `unexpected async bcrypt hash: ${h}`,
  );
  assert(await password.verify("async-bcrypt", h), "async bcrypt verify passes");
  assert(
    !(await password.verify("wrong-bcrypt", h)),
    "async bcrypt wrong password fails",
  );
});

test("malformed hashes return false and invalid options or algorithms throw", () => {
  const badHashes = [
    "",
    "not-a-hash",
    "$argon2id$v=19$bad",
    "$argon2id$v=19$m=999999999,t=2,p=1$c29tZXNhbHQ$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc",
    "$argon2id$v=18$m=4096,t=2,p=1$c29tZXNhbHQ$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc",
    "$argon2id$v=19$m=4096,t=2,p=1$!!!$CTFhFdXPJO1aFaMaO6Mm5c8y7cJHAph8ArZWb2GRPPc",
    "$2b$10$tooshort",
    "$2b$03$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
    "$2b$32$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
    "$2b$04$uhBRtjlI4hVNqKHYEJgcK*B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
    "$2x$04$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq",
  ];
  for (const bad of badHashes) {
    assert(
      !password.verifySync("anything", bad),
      `malformed hash must return false: ${bad}`,
    );
  }

  // Cost range validation (4..31).
  let caughtLow = false;
  try {
    password.hashSync("pw", { algorithm: "bcrypt", cost: 3 });
  } catch (_e) {
    caughtLow = true;
  }
  assert(caughtLow, "bcrypt cost 3 must throw");

  let caughtHigh = false;
  try {
    password.hashSync("pw", { algorithm: "bcrypt", cost: 32 });
  } catch (_e) {
    caughtHigh = true;
  }
  assert(caughtHigh, "bcrypt cost 32 must throw");

  // Unknown and unsupported algorithms throw.
  for (const alg of ["sha256", "md5", "argon2i", "argon2d"]) {
    let threwHash = false;
    try {
      password.hashSync("pw", alg);
    } catch (_e) {
      threwHash = true;
    }
    assert(threwHash, `hashSync with '${alg}' must throw`);

    let threwVerify = false;
    try {
      password.verifySync("pw", "$2b$04$uhBRtjlI4hVNqKHYEJgcK.B4NQFXhKH5Ol8pyXOJZ5NUiQjXjyDsq", alg);
    } catch (_e) {
      threwVerify = true;
    }
    assert(threwVerify, `verifySync with '${alg}' must throw`);
  }
});
