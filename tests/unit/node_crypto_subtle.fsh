// Unit tests for Web Crypto SubtleCrypto, CryptoKey, and CryptoKeyPair.
import { Buffer } from "std:buffer";
import {
  CryptoKey,
  subtle,
  SubtleCrypto,
  SubtleError,
  webcrypto,
  type CryptoKeyPair,
  type KeyUsage,
  type SubtleJsonWebKey,
} from "../../src/std/modules/crypto-subtle.fsh";
import { CRYPTO_OPENSSL_NAMES, STD_MODULES } from "../../src/std.fsh";
import { same } from "./support.fsh";

function utf8(s: string): u8[] {
  return new TextEncoder().encode(s);
}

test("crypto.subtle module registration and OpenSSL export manifest", () => {
  const src = STD_MODULES["crypto"];
  assert(src !== undefined, "STD_MODULES entry for crypto");
  assert(
    !src!.includes('from "./crypto.fsh"'),
    "concatenated std:crypto should strip crypto.fsh import",
  );
  assert(
    !src!.includes('from "./crypto-openssl.fsh"'),
    "concatenated std:crypto should strip crypto-openssl.fsh import",
  );
  assert(subtle instanceof SubtleCrypto, "subtle is SubtleCrypto");
  assert(webcrypto.subtle instanceof SubtleCrypto, "webcrypto.subtle is SubtleCrypto");

  for (const name of [
    "subtle",
    "SubtleCrypto",
    "CryptoKey",
    "CryptoKeyPair",
    "SubtleError",
    "webcrypto",
  ]) {
    assert(
      CRYPTO_OPENSSL_NAMES.has(name),
      `CRYPTO_OPENSSL_NAMES should include ${name}`,
    );
  }
});

test("subtle.digest for SHA-1, SHA-256, SHA-384, SHA-512 and unknown algorithm rejection", async () => {
  const abc = utf8("abc");
  const d1 = await subtle.digest("SHA-1", abc.clone());
  same(d1.toHex(), "a9993e364706816aba3e25717850c26c9cd0d89d", "SHA-1('abc')");

  const d256 = await subtle.digest("sha-256", abc.clone());
  same(
    d256.toHex(),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    "SHA-256('abc')",
  );

  const d384 = await subtle.digest({ name: "SHA-384" }, abc.clone());
  same(
    d384.toHex(),
    "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
    "SHA-384('abc')",
  );

  const d512 = await subtle.digest({ name: "sha-512" }, abc.clone());
  same(
    d512.toHex(),
    "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
    "SHA-512('abc')",
  );

  const ws = webcrypto.subtle;
  const empty256 = await ws.digest("SHA-256", []);
  same(
    empty256.toHex(),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    "SHA-256('')",
  );

  let errName = "";
  try {
    const _bad = await subtle.digest("MD5", abc);
  } catch (e) {
    errName = e.name;
  }
  same(errName, "NotSupportedError", "unknown digest algorithm rejected");
});

test("AES-GCM generateKey, importKey/exportKey (raw & jwk), and encrypt/decrypt with AAD", async () => {
  // 1. Official NIST AES-256-GCM vector
  const keyBytes = Buffer.from(
    "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
    "hex",
  );
  const iv = Buffer.from("cafebabefacedbaddecaf888", "hex");
  const aad = Buffer.from("feedfacedeadbeeffeedfacedeadbeefabaddad2", "hex");
  const plain = Buffer.from(
    "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
    "hex",
  );
  const expectedSealed =
    "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662" +
    "76fc6ece0f4e1768cddf8853bb2d551b";

  const key = await subtle.importKey(
    "raw",
    keyBytes,
    { name: "AES-GCM" },
    true,
    ["encrypt", "decrypt"],
  );
  assert(key instanceof CryptoKey, "instanceof CryptoKey");
  same(key.type, "secret", "AES-GCM key type");
  assert(key.extractable, "AES-GCM extractable");
  same(key.algorithm.name, "AES-GCM", "AES-GCM algorithm.name");
  assert(key.algorithm.length === 256, "AES-GCM algorithm.length");

  const sealed = await subtle.encrypt(
    { name: "AES-GCM", iv: iv.clone(), additionalData: aad.clone() },
    key,
    plain.clone(),
  );
  same(sealed.toHex(), expectedSealed, "AES-GCM NIST ciphertext || tag");

  const opened = await subtle.decrypt(
    { name: "AES-GCM", iv: iv.clone(), additionalData: aad.clone(), tagLength: 128 },
    key,
    sealed.clone(),
  );
  same(opened.toHex(), plain.toHex(), "AES-GCM NIST decrypted plaintext");

  // 2. Round-trip generateKey -> raw & jwk export -> import -> encrypt/decrypt
  const gen = await subtle.generateKey({ name: "AES-GCM", length: 256 }, true, [
    "encrypt",
    "decrypt",
  ]);
  const rawExp = await subtle.exportKey("raw", gen);
  assert(rawExp.length === 32, "AES-GCM exported raw length");
  const jwkExp = await subtle.exportKey("jwk", gen);
  same(jwkExp.kty, "oct", "AES-GCM JWK kty");
  same(jwkExp.alg ?? "", "A256GCM", "AES-GCM JWK alg");
  assert(jwkExp.ext === true, "AES-GCM JWK ext");

  const fromJwk = await subtle.importKey("jwk", jwkExp, "AES-GCM", true, [
    "encrypt",
    "decrypt",
  ]);
  const msg = utf8("secret message for webcrypto");
  const ct = await subtle.encrypt(
    { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("hdr") },
    gen,
    msg,
  );
  const pt = await subtle.decrypt(
    { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("hdr") },
    fromJwk,
    ct.clone(),
  );
  same(new TextDecoder().decode(pt), "secret message for webcrypto", "JWK round-trip decrypt");

  // 3. Empty plaintext with AAD
  const emptyPlain: u8[] = [];
  const emptySealed = await subtle.encrypt(
    { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("meta") },
    gen,
    emptyPlain,
  );
  assert(emptySealed.length === 16, "empty plaintext yields 16-byte tag");
  const emptyOpened = await subtle.decrypt(
    { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("meta") },
    gen,
    emptySealed,
  );
  assert(emptyOpened.length === 0, "empty plaintext decrypts to empty");

  // 4. Tampered ciphertext, tag, AAD, and truncated ciphertext all fail with OperationError
  let badCt = ct.clone();
  badCt[0] = badCt[0] ^ 0x01;
  let err = "";
  try {
    const _x = await subtle.decrypt(
      { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("hdr") },
      gen,
      badCt,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "tampered ciphertext rejected");

  let badTag = ct.clone();
  badTag[badTag.length - 1] = badTag[badTag.length - 1] ^ 0x80;
  err = "";
  try {
    const _x = await subtle.decrypt(
      { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("hdr") },
      gen,
      badTag,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "tampered tag rejected");

  err = "";
  try {
    const _x = await subtle.decrypt(
      { name: "AES-GCM", iv: iv.clone(), additionalData: utf8("wrong-hdr") },
      gen,
      ct,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "tampered AAD rejected");

  err = "";
  try {
    const _x = await subtle.decrypt(
      { name: "AES-GCM", iv: iv.clone() },
      gen,
      [1, 2, 3],
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "truncated ciphertext rejected");
});

test("HMAC generateKey, importKey/exportKey (raw & jwk), and sign/verify", async () => {
  // RFC 4231 Test Case 2 (HMAC-SHA-256)
  const key = await subtle.importKey(
    "raw",
    utf8("Jefe"),
    { name: "HMAC", hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const data = utf8("what do ya want for nothing?");
  const mac = await subtle.sign("HMAC", key, data.clone());
  same(
    mac.toHex(),
    "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "HMAC-SHA-256 RFC 4231 vector",
  );
  assert(await subtle.verify("HMAC", key, mac.clone(), data.clone()), "HMAC valid verify");
  assert(
    !(await subtle.verify("HMAC", key, mac.clone(), utf8("tampered"))),
    "HMAC tampered data fails",
  );
  let badMac = mac.clone();
  badMac[0] = badMac[0] ^ 0xff;
  assert(
    !(await subtle.verify("HMAC", key, badMac, data.clone())),
    "HMAC tampered sig fails",
  );
  assert(
    !(await subtle.verify("HMAC", key, mac.slice(0, 16), data)),
    "HMAC wrong-length sig returns false",
  );

  // Generate HMAC-SHA-384 and round-trip via raw and JWK
  const gen = await subtle.generateKey(
    { name: "HMAC", hash: { name: "SHA-384" } },
    true,
    ["sign", "verify"],
  );
  assert(gen.algorithm.length === 1024, "HMAC-SHA-384 default key length");
  const raw = await subtle.exportKey("raw", gen);
  assert(raw.length === 128, "HMAC-SHA-384 exported raw bytes");
  const jwk = await subtle.exportKey("jwk", gen);
  same(jwk.kty, "oct", "HMAC JWK kty");
  same(jwk.alg ?? "", "HS384", "HMAC JWK alg");

  const reimported = await subtle.importKey(
    "jwk",
    jwk,
    { name: "HMAC", hash: "SHA-384" },
    false,
    ["verify"],
  );
  const sig = await subtle.sign({ name: "HMAC" }, gen, utf8("payload"));
  assert(
    await subtle.verify({ name: "HMAC" }, reimported, sig, utf8("payload")),
    "HMAC JWK round-trip verify",
  );
});

test("Ed25519 generateKey, importKey/exportKey (raw, pkcs8, spki, jwk), and sign/verify", async () => {
  const pair: CryptoKeyPair = await subtle.generateKey("Ed25519", true, [
    "sign",
    "verify",
  ]);
  same(pair.privateKey.type, "private", "Ed25519 private type");
  same(pair.publicKey.type, "public", "Ed25519 public type");
  assert(pair.publicKey.extractable, "Ed25519 generated public key extractable");
  assert(pair.privateKey.extractable, "Ed25519 generated private key extractable");

  const msg = utf8("ed25519 webcrypto payload");
  const sig = await subtle.sign("Ed25519", pair.privateKey, msg.clone());
  assert(sig.length === 64, "Ed25519 signature is 64 bytes");
  assert(await subtle.verify("Ed25519", pair.publicKey, sig.clone(), msg.clone()), "Ed25519 valid verify");
  assert(
    !(await subtle.verify("Ed25519", pair.publicKey, sig.clone(), utf8("tampered"))),
    "Ed25519 tampered data fails",
  );
  let badSig = sig.clone();
  badSig[10] = badSig[10] ^ 1;
  assert(
    !(await subtle.verify("Ed25519", pair.publicKey, badSig, msg.clone())),
    "Ed25519 tampered sig fails",
  );

  // Round-trip all 4 formats: raw, pkcs8, spki, jwk
  const rawPub = await subtle.exportKey("raw", pair.publicKey);
  assert(rawPub.length === 32, "Ed25519 raw public key is 32 bytes");
  const spkiPub = await subtle.exportKey("spki", pair.publicKey);
  assert(spkiPub.length > 32, "Ed25519 SPKI DER non-empty");
  const pkcs8Priv = await subtle.exportKey("pkcs8", pair.privateKey);
  assert(pkcs8Priv.length > 32, "Ed25519 PKCS#8 DER non-empty");
  const jwkPriv = await subtle.exportKey("jwk", pair.privateKey);
  same(jwkPriv.kty, "OKP", "Ed25519 JWK kty");
  same(jwkPriv.crv ?? "", "Ed25519", "Ed25519 JWK crv");
  assert(jwkPriv.x !== undefined && jwkPriv.d !== undefined, "Ed25519 private JWK has x & d");
  const jwkPub = await subtle.exportKey("jwk", pair.publicKey);
  assert(jwkPub.x !== undefined && jwkPub.d === undefined, "Ed25519 public JWK has x only");

  const impRawPub = await subtle.importKey("raw", rawPub, "Ed25519", true, ["verify"]);
  const impSpkiPub = await subtle.importKey("spki", spkiPub, { name: "Ed25519" }, true, ["verify"]);
  const impPkcs8Priv = await subtle.importKey("pkcs8", pkcs8Priv, "Ed25519", false, ["sign"]);
  const impJwkPriv = await subtle.importKey("jwk", jwkPriv, "Ed25519", false, ["sign"]);
  const impJwkPub = await subtle.importKey("jwk", jwkPub, "Ed25519", true, ["verify"]);

  const sig2 = await subtle.sign("Ed25519", impPkcs8Priv, msg.clone());
  const sig3 = await subtle.sign("Ed25519", impJwkPriv, msg.clone());
  assert(await subtle.verify("Ed25519", impRawPub, sig2, msg.clone()), "PKCS#8 -> raw verify");
  assert(await subtle.verify("Ed25519", impSpkiPub, sig3, msg.clone()), "JWK priv -> SPKI verify");
  assert(await subtle.verify("Ed25519", impJwkPub, sig, msg), "orig -> JWK pub verify");
});

test("ECDSA P-256 generateKey, importKey/exportKey (raw, pkcs8, spki, jwk), and IEEE P1363 sign/verify", async () => {
  const pair: CryptoKeyPair = await subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  same(pair.privateKey.algorithm.name, "ECDSA", "ECDSA algorithm.name");
  same(pair.privateKey.algorithm.namedCurve ?? "", "P-256", "ECDSA namedCurve");

  const msg = utf8("ecdsa p256 webcrypto payload");
  const sig = await subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    pair.privateKey,
    msg.clone(),
  );
  assert(sig.length === 64, "ECDSA P-256 Web Crypto signature is 64-byte IEEE P1363");
  assert(
    await subtle.verify(
      { name: "ECDSA", hash: { name: "SHA-256" } },
      pair.publicKey,
      sig.clone(),
      msg.clone(),
    ),
    "ECDSA P-256 valid verify",
  );
  assert(
    !(await subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      pair.publicKey,
      sig.clone(),
      utf8("tampered"),
    )),
    "ECDSA P-256 tampered data fails",
  );
  let badSig = sig.clone();
  badSig[63] = badSig[63] ^ 1;
  assert(
    !(await subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      pair.publicKey,
      badSig,
      msg.clone(),
    )),
    "ECDSA P-256 tampered sig fails",
  );
  assert(
    !(await subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      pair.publicKey,
      sig.slice(0, 63),
      msg.clone(),
    )),
    "ECDSA P-256 wrong-length sig returns false",
  );

  // Round-trip all 4 formats: raw (65-byte uncompressed), pkcs8, spki, jwk
  const rawPub = await subtle.exportKey("raw", pair.publicKey);
  assert(rawPub.length === 65 && rawPub[0] === 0x04, "ECDSA P-256 raw public key is 65 bytes 0x04||x||y");
  const spkiPub = await subtle.exportKey("spki", pair.publicKey);
  const pkcs8Priv = await subtle.exportKey("pkcs8", pair.privateKey);
  const jwkPriv = await subtle.exportKey("jwk", pair.privateKey);
  same(jwkPriv.kty, "EC", "ECDSA JWK kty");
  same(jwkPriv.crv ?? "", "P-256", "ECDSA JWK crv");
  assert(
    jwkPriv.x !== undefined && jwkPriv.y !== undefined && jwkPriv.d !== undefined,
    "ECDSA private JWK has x, y, d",
  );
  const jwkPub = await subtle.exportKey("jwk", pair.publicKey);
  assert(
    jwkPub.x !== undefined && jwkPub.y !== undefined && jwkPub.d === undefined,
    "ECDSA public JWK has x, y only",
  );

  const impRawPub = await subtle.importKey(
    "raw",
    rawPub,
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["verify"],
  );
  const impSpkiPub = await subtle.importKey(
    "spki",
    spkiPub,
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["verify"],
  );
  const impPkcs8Priv = await subtle.importKey(
    "pkcs8",
    pkcs8Priv,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const impJwkPriv = await subtle.importKey(
    "jwk",
    jwkPriv,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const impJwkPub = await subtle.importKey(
    "jwk",
    jwkPub,
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["verify"],
  );

  const sig2 = await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, impPkcs8Priv, msg.clone());
  const sig3 = await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, impJwkPriv, msg.clone());
  assert(
    await subtle.verify({ name: "ECDSA", hash: "SHA-256" }, impRawPub, sig2, msg.clone()),
    "ECDSA PKCS#8 -> raw verify",
  );
  assert(
    await subtle.verify({ name: "ECDSA", hash: "SHA-256" }, impSpkiPub, sig3, msg.clone()),
    "ECDSA JWK priv -> SPKI verify",
  );
  assert(
    await subtle.verify({ name: "ECDSA", hash: "SHA-256" }, impJwkPub, sig, msg),
    "ECDSA orig -> JWK pub verify",
  );
});

test("extractable: false and usages security invariants are strictly enforced", async () => {
  // 1. extractable: false blocks exportKey with InvalidAccessError
  const nonExtAes = await subtle.generateKey({ name: "AES-GCM", length: 256 }, false, [
    "encrypt",
  ]);
  let err = "";
  try {
    const _r = await subtle.exportKey("raw", nonExtAes);
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "non-extractable AES raw export blocked");

  err = "";
  try {
    const _j = await subtle.exportKey("jwk", nonExtAes);
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "non-extractable AES jwk export blocked");

  // 2. AES encrypt-only key blocks decrypt
  const iv = Buffer.from("000102030405060708090a0b", "hex");
  const ct = await subtle.encrypt({ name: "AES-GCM", iv: iv.clone() }, nonExtAes, utf8("hi"));
  err = "";
  try {
    const _pt = await subtle.decrypt({ name: "AES-GCM", iv: iv.clone() }, nonExtAes, ct);
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "encrypt-only key blocks decrypt");

  // 3. HMAC sign-only key blocks verify; verify-only key blocks sign
  const hmacSignOnly = await subtle.importKey(
    "raw",
    utf8("secret"),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await subtle.sign("HMAC", hmacSignOnly, utf8("msg"));
  err = "";
  try {
    const _ok = await subtle.verify("HMAC", hmacSignOnly, sig.clone(), utf8("msg"));
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "HMAC sign-only key blocks verify");

  // 4. Non-extractable asymmetric private key blocks pkcs8/jwk export
  const edPair = await subtle.generateKey("Ed25519", false, ["sign", "verify"]);
  err = "";
  try {
    const _p = await subtle.exportKey("pkcs8", edPair.privateKey);
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "non-extractable Ed25519 private pkcs8 export blocked");

  // 5. Public key cannot sign; private key cannot verify
  err = "";
  try {
    const _s = await subtle.sign("Ed25519", edPair.publicKey, utf8("x"));
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "Ed25519 public key blocks sign");

  err = "";
  try {
    const _v = await subtle.verify("Ed25519", edPair.privateKey, sig, utf8("x"));
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "Ed25519 private key blocks verify");

  // 6. Invalid usages at import/generate time
  err = "";
  try {
    const _k = await subtle.generateKey({ name: "HMAC", hash: "SHA-256" }, false, [
      "encrypt",
    ]);
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "HMAC rejects encrypt usage");

  err = "";
  try {
    const rawPub = await subtle.exportKey("raw", edPair.publicKey);
    const _k = await subtle.importKey("raw", rawPub, "Ed25519", true, ["sign"]);
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "Ed25519 public key rejects sign usage");

  // 7. JWK ext: false blocks importing as extractable: true
  const nonExtJwk: SubtleJsonWebKey = {
    kty: "oct",
    k: Buffer.from("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "hex")
      .toBase64({ alphabet: "base64url", omitPadding: true }),
    alg: "A256GCM",
    ext: false,
    key_ops: ["encrypt"],
  };
  err = "";
  try {
    const _k = await subtle.importKey("jwk", nonExtJwk.clone(), "AES-GCM", true, ["encrypt"]);
  } catch (e) {
    err = e.name;
  }
  same(err, "DataError", "JWK ext:false blocks extractable:true import");

  // JWK key_ops blocks unpermitted usage
  err = "";
  try {
    const _k = await subtle.importKey("jwk", nonExtJwk.clone(), "AES-GCM", false, ["decrypt"]);
  } catch (e) {
    err = e.name;
  }
  same(err, "DataError", "JWK key_ops blocks decrypt when only encrypt listed");

  // JWK alg mismatch rejected
  const badAlgJwk: SubtleJsonWebKey = {
    kty: "oct",
    k: nonExtJwk.k,
    alg: "HS256",
  };
  err = "";
  try {
    const _k = await subtle.importKey("jwk", badAlgJwk, "AES-GCM", false, ["encrypt"]);
  } catch (e) {
    err = e.name;
  }
  same(err, "DataError", "JWK alg mismatch rejected");
});

test("deriveBits for PBKDF2 and HKDF against RFC test vectors and validation", async () => {
  // 1. PBKDF2-HMAC-SHA1 RFC 6070 vector: password="password", salt="salt", c=1, dkLen=20
  const pbkdfKey = await subtle.importKey(
    "raw",
    utf8("password"),
    "PBKDF2",
    false,
    ["deriveBits"],
  );
  const pb1 = await subtle.deriveBits(
    { name: "PBKDF2", salt: utf8("salt"), iterations: 1, hash: "SHA-1" },
    pbkdfKey,
    160,
  );
  same(
    pb1.toHex(),
    "0c60c80f961f0e71f3a9b524af6012062fe037a6",
    "PBKDF2-SHA1 RFC 6070 c=1",
  );

  // PBKDF2-HMAC-SHA256 vector: password="password", salt="salt", c=1, dkLen=32
  const pb256 = await subtle.deriveBits(
    { name: "PBKDF2", salt: utf8("salt"), iterations: 1, hash: { name: "SHA-256" } },
    pbkdfKey,
    256,
  );
  same(
    pb256.toHex(),
    "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
    "PBKDF2-SHA256 c=1",
  );

  // 2. HKDF-SHA-256 RFC 5869 Appendix A.1
  const ikm = Buffer.from("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b", "hex");
  const hkdfSalt = Buffer.from("000102030405060708090a0b0c", "hex");
  const hkdfInfo = Buffer.from("f0f1f2f3f4f5f6f7f8f9", "hex");
  const hkdfKey = await subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  const okm = await subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt: hkdfSalt.clone(), info: hkdfInfo.clone() },
    hkdfKey,
    42 * 8,
  );
  same(
    okm.toHex(),
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
    "HKDF-SHA-256 RFC 5869 A.1",
  );

  // Length 0 returns empty
  const zero = await subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt: hkdfSalt, info: hkdfInfo },
    hkdfKey,
    0,
  );
  assert(zero.length === 0, "deriveBits length 0 returns empty");

  // Invalid lengths rejected
  let err = "";
  try {
    const _x = await subtle.deriveBits(
      { name: "PBKDF2", salt: utf8("s"), iterations: 1, hash: "SHA-256" },
      pbkdfKey,
      12,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "deriveBits non-multiple-of-8 rejected");

  err = "";
  try {
    const _x = await subtle.deriveBits(
      { name: "PBKDF2", salt: utf8("s"), iterations: 1, hash: "SHA-256" },
      pbkdfKey,
      -8,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "deriveBits negative length rejected");

  err = "";
  try {
    const _x = await subtle.deriveBits(
      { name: "PBKDF2", salt: utf8("s"), iterations: 1, hash: "SHA-256" },
      pbkdfKey,
      2147483648 * 8,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "OperationError", "PBKDF2 excessive length rejected with OperationError");

  // Missing deriveBits usage rejected
  const deriveKeyOnly = await subtle.importKey("raw", utf8("pw"), "PBKDF2", false, [
    "deriveKey",
  ]);
  err = "";
  try {
    const _x = await subtle.deriveBits(
      { name: "PBKDF2", salt: utf8("s"), iterations: 1, hash: "SHA-256" },
      deriveKeyOnly,
      128,
    );
  } catch (e) {
    err = e.name;
  }
  same(err, "InvalidAccessError", "deriveBits without deriveBits usage rejected");

  // PBKDF2/HKDF extractable:true rejected
  err = "";
  try {
    const _k = await subtle.importKey("raw", utf8("pw"), "PBKDF2", true, ["deriveBits"]);
  } catch (e) {
    err = e.name;
  }
  same(err, "SyntaxError", "PBKDF2 extractable:true rejected");
});
