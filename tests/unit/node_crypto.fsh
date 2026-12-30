// Unit tests for node:crypto's key, signature, HMAC, encoding, and AEAD cipher APIs.
import { Buffer } from "std:buffer";
import {
  createHash,
  createHmac,
  createSecretKey,
  Hash,
  hash,
  Hmac,
  hmac,
  randomBytes,
  SecretKeyObject,
} from "../../src/std/modules/crypto.fsh";
import {
  CipherGCM,
  createCipheriv,
  createDecipheriv,
  createSign,
  createVerify,
  DecipherGCM,
  DecryptError,
  generateKeyPair,
  generateKeyPairSync,
  Sign,
  sign,
  Verify,
  verify,
} from "../../src/std/modules/crypto-openssl.fsh";
import { CRYPTO_OPENSSL_NAMES, STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

test("node:crypto module registration and OpenSSL export manifest", () => {
  const src = STD_MODULES["crypto"];
  assert(src !== undefined, "STD_MODULES entry for crypto");
  assert(
    !src!.includes('from "./crypto.fsh"'),
    "concatenated std:crypto should strip standalone crypto.fsh import",
  );
  same(stdModule("node:crypto") ?? "", "crypto", "node:crypto specifier");
  same(stdModule("std:crypto") ?? "", "crypto", "std:crypto specifier");
  same(stdModule("crypto") ?? "", "crypto", "bare crypto specifier");

  for (const name of [
    "createCipheriv",
    "createDecipheriv",
    "CipherGCM",
    "DecipherGCM",
    "generateKeyPair",
    "generateKeyPairSync",
    "createSign",
    "createVerify",
    "Sign",
    "Verify",
  ]) {
    assert(
      CRYPTO_OPENSSL_NAMES.has(name),
      `CRYPTO_OPENSSL_NAMES should include ${name}`,
    );
  }
});

test("createSecretKey and SecretKeyObject export in buffer and jwk formats", () => {
  const raw: u8[] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08];
  const key = createSecretKey(raw);
  assert(key instanceof SecretKeyObject, "instanceof SecretKeyObject");
  same(key.type, "secret", "key.type");
  assert(key.symmetricKeySize === 8, "symmetricKeySize");
  same(key.export().toHex(), "0102030405060708", "export() raw bytes");
  same(
    key.export({ format: "buffer" }).toHex(),
    "0102030405060708",
    "export({ format: 'buffer' })",
  );
  const jwk = key.export({ format: "jwk" });
  same(jwk.kty, "oct", "jwk.kty");
  same(jwk.k, "AQIDBAUGBwg", "jwk.k base64url");

  const fromHex = createSecretKey("68656c6c6f", "hex");
  same(new TextDecoder().decode(fromHex.export()), "hello", "hex secret key");
  const fromB64 = createSecretKey("aGVsbG8=", "base64");
  same(new TextDecoder().decode(fromB64.export()), "hello", "base64 secret key");
  const fromB64Url = createSecretKey("aGVsbG8", "base64url");
  same(
    new TextDecoder().decode(fromB64Url.export()),
    "hello",
    "base64url secret key",
  );
});

test("Hmac class, createHmac with SecretKeyObject, and encoding arguments on createHash/createHmac", () => {
  // Known SHA-256("abc")
  const abcSha256 =
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";

  // Hash.update with hex, base64, base64url, latin1, utf8
  same(
    createHash("sha256").update("616263", "hex").digest("hex"),
    abcSha256,
    "createHash update hex",
  );
  same(
    createHash("sha256").update("YWJj", "base64").digest("hex"),
    abcSha256,
    "createHash update base64",
  );
  same(
    createHash("sha256").update("YWJj", "base64url").digest("hex"),
    abcSha256,
    "createHash update base64url",
  );
  same(
    createHash("sha256").update("abc", "utf8").digest("hex"),
    abcSha256,
    "createHash update utf8",
  );
  same(
    createHash("sha256").update("abc", "latin1").digest("hex"),
    abcSha256,
    "createHash update latin1",
  );

  // Default encoding option on createHash and createHmac
  same(
    createHash("sha256", { defaultEncoding: "hex" })
      .update("6162")
      .update("63")
      .digest("hex"),
    abcSha256,
    "createHash defaultEncoding hex",
  );
  same(
    createHash("sha256", { encoding: "base64" }).update("YWJj").digest("hex"),
    abcSha256,
    "createHash encoding option base64",
  );

  // Digest encodings: raw Buffer, hex, base64, base64url, latin1
  const rawDigest = createHash("sha256").update("abc").digest();
  assert(rawDigest.length === 32, "raw digest length");
  same(rawDigest.toHex(), abcSha256, "raw digest matches hex");
  same(
    createHash("sha256").update("abc").digest("base64"),
    "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=",
    "digest base64",
  );
  same(
    createHash("sha256").update("abc").digest("base64url"),
    "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0",
    "digest base64url",
  );
  same(
    hash("sha256", "abc", "base64url"),
    "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0",
    "one-shot hash base64url",
  );

  // Hmac class and createHmac with SecretKeyObject
  const secret = createSecretKey("Jefe");
  const expectedMac =
    "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843";
  let mac1 = createHmac("sha256", secret.clone());
  assert(mac1 instanceof Hmac, "createHmac returns Hmac");
  assert(mac1 instanceof Hash, "Hmac extends Hash");
  mac1.update("what do ya want ");
  mac1.update("for nothing?", "utf8");
  same(mac1.digest("hex"), expectedMac, "createHmac with SecretKeyObject");

  // Reuse secret key in new Hmac and one-shot hmac()
  let mac2 = new Hmac("sha256", secret.clone());
  mac2.update(
    Buffer.from("what do ya want for nothing?").toString("hex"),
    "hex",
  );
  same(mac2.digest("hex"), expectedMac, "new Hmac with hex update");
  same(
    hmac("sha256", secret.clone(), "what do ya want for nothing?").toHex(),
    expectedMac,
    "one-shot hmac with SecretKeyObject",
  );

  // createHmac with defaultEncoding option and base64/base64url/raw digests
  const mac3 = createHmac("sha256", secret, { defaultEncoding: "base64" })
    .update(Buffer.from("what do ya want for nothing?").toString("base64"))
    .digest();
  same(mac3.toHex(), expectedMac, "createHmac defaultEncoding + raw digest");
});

test("generateKeyPairSync and async generateKeyPair with sign/verify and createSign/createVerify", async () => {
  // Ed25519 sync + async key pair generation and one-shot sign/verify
  const edSync = generateKeyPairSync("ed25519");
  same(edSync.publicKey.type, "public", "ed25519 public type");
  same(edSync.privateKey.type, "private", "ed25519 private type");
  same(edSync.publicKey.asymmetricKeyType, "ed25519", "ed25519 key type");
  const edSig = sign(null, "signed payload", edSync.privateKey);
  assert(edSig.length === 64, "ed25519 sig length");
  assert(
    verify(null, "signed payload", edSync.publicKey, edSig),
    "ed25519 valid verify",
  );
  assert(
    !verify(null, "tampered payload", edSync.publicKey, edSig),
    "ed25519 tampered data fails",
  );
  let badEdSig = edSig.clone();
  badEdSig[0] = badEdSig[0] ^ 0xff;
  assert(
    !verify(null, "signed payload", edSync.publicKey, badEdSig),
    "ed25519 tampered sig fails",
  );

  const edAsync = await generateKeyPair("ed25519");
  const edAsyncSig = sign(null, "async msg", edAsync.privateKey);
  assert(
    verify(null, "async msg", edAsync.publicKey, edAsyncSig),
    "async ed25519 verify",
  );
  assert(
    !verify(null, "async msg", edSync.publicKey, edAsyncSig),
    "wrong ed25519 key fails",
  );

  // EC P-256 async key pair + createSign / createVerify streaming
  const ecPair = await generateKeyPair("ec", { namedCurve: "P-256" });
  same(ecPair.publicKey.asymmetricKeyType, "ec", "ec key type");

  let signer = createSign("SHA256");
  assert(signer instanceof Sign, "createSign returns Sign");
  signer.update("hello ");
  signer.update("776f726c64", "hex"); // "world"
  const sigHex = signer.sign(ecPair.privateKey, "hex");
  assert(sigHex.length > 0, "hex signature non-empty");

  let verifier = createVerify("sha256");
  assert(verifier instanceof Verify, "createVerify returns Verify");
  verifier.update("hello world", "utf8");
  assert(
    verifier.verify(ecPair.publicKey, sigHex, "hex"),
    "createVerify valid hex signature",
  );

  // Verify tampered data fails
  let badDataVerifier = createVerify("SHA256");
  badDataVerifier.update("hello world!");
  assert(
    !badDataVerifier.verify(ecPair.publicKey, sigHex, "hex"),
    "createVerify tampered data fails",
  );

  // Verify tampered signature fails
  const rawSig = createSign("sha256").update("chunk1").update("chunk2").sign(
    ecPair.privateKey,
  );
  assert(
    createVerify("sha256").update("chunk1chunk2").verify(
      ecPair.publicKey,
      rawSig.clone(),
    ),
    "createSign/createVerify raw Buffer interop",
  );
  assert(
    verify("sha256", "chunk1chunk2", ecPair.publicKey, rawSig),
    "createSign interoperates with one-shot verify",
  );

  let badEcSig = rawSig.clone();
  badEcSig[badEcSig.length - 1] = badEcSig[badEcSig.length - 1] ^ 1;
  assert(
    !createVerify("sha256").update("chunk1chunk2").verify(
      ecPair.publicKey,
      badEcSig,
    ),
    "createVerify tampered raw signature fails",
  );

  // Base64 signature encoding
  const b64Sig = createSign("sha256").update("b64-test").sign(
    ecPair.privateKey,
    "base64",
  );
  assert(
    createVerify("sha256").update("b64-test").verify(
      ecPair.publicKey,
      b64Sig,
      "base64",
    ),
    "createSign/createVerify base64 signature",
  );
});

test("createCipheriv and createDecipheriv for AES-256-GCM and ChaCha20-Poly1305", () => {
  try {
    // 1. Official NIST AES-256-GCM vector
    const gcmKey = Buffer.from(
      "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
      "hex",
    );
    const gcmIv = Buffer.from("cafebabefacedbaddecaf888", "hex");
    const gcmAad = Buffer.from(
      "feedfacedeadbeeffeedfacedeadbeefabaddad2",
      "hex",
    );
    const gcmPlain = Buffer.from(
      "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
      "hex",
    );
    const gcmExpectedCt =
      "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662";
    const gcmExpectedTag = "76fc6ece0f4e1768cddf8853bb2d551b";

    let gcmCipher = createCipheriv("aes-256-gcm", gcmKey.clone(), gcmIv.clone());
    assert(gcmCipher instanceof CipherGCM, "instanceof CipherGCM");
    gcmCipher.setAAD(gcmAad.clone());
    const gcmPart1 = gcmCipher.update(gcmPlain.slice(0, 20));
    const gcmPart2 = gcmCipher.update(gcmPlain.slice(20));
    const gcmFinal = gcmCipher.final();
    const gcmCt = Buffer.concat([gcmPart1, gcmPart2, gcmFinal]);
    const gcmTag = gcmCipher.getAuthTag();
    same(gcmCt.toHex(), gcmExpectedCt, "AES-256-GCM ciphertext vector");
    same(gcmTag.toHex(), gcmExpectedTag, "AES-256-GCM auth tag vector");

    let gcmDecipher = createDecipheriv("AES-256-GCM", gcmKey, gcmIv);
    assert(gcmDecipher instanceof DecipherGCM, "instanceof DecipherGCM");
    gcmDecipher.setAAD(gcmAad);
    gcmDecipher.setAuthTag(gcmTag);
    const gcmDec = Buffer.concat([
      gcmDecipher.update(gcmCt.slice(0, 15)),
      gcmDecipher.update(gcmCt.slice(15)),
      gcmDecipher.final(),
    ]);
    same(gcmDec.toHex(), gcmPlain.toHex(), "AES-256-GCM decrypted plaintext");

    // 2. Official RFC 8439 ChaCha20-Poly1305 vector
    let chachaKeyBytes: u8[] = [];
    for (let i = 0x80; i < 0xa0; i++) chachaKeyBytes.push(i as u8);
    const chachaKey = createSecretKey(chachaKeyBytes);
    const chachaIv = Buffer.from("070000004041424344454647", "hex");
    const chachaAad = Buffer.from("50515253c0c1c2c3c4c5c6c7", "hex");
    const chachaPlain =
      "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
    const chachaExpectedCt =
      "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116";
    const chachaExpectedTag = "1ae10b594f09e26a7e902ecbd0600691";

    let cc = createCipheriv(
      "chacha20-poly1305",
      chachaKey.clone(),
      chachaIv.clone(),
      {
        authTagLength: 16,
      },
    );
    cc.setAAD(chachaAad.clone());
    const ccCtHex = cc.update(chachaPlain, "utf8", "hex") + cc.final("hex");
    const ccTag = cc.getAuthTag();
    same(ccCtHex, chachaExpectedCt, "ChaCha20-Poly1305 ciphertext vector");
    same(ccTag.toHex(), chachaExpectedTag, "ChaCha20-Poly1305 auth tag vector");

    let cd = createDecipheriv("chacha20-poly1305", chachaKey, chachaIv);
    cd.setAAD(chachaAad);
    cd.setAuthTag(ccTag.toHex(), "hex");
    const ccDec = cd.update(ccCtHex, "hex", "utf8") + cd.final("utf8");
    same(ccDec, chachaPlain, "ChaCha20-Poly1305 decrypted plaintext");

    // 3. Empty plaintext with AAD
    const emptyKey = randomBytes(32);
    const emptyIv = randomBytes(12);
    let ec = createCipheriv("aes-256-gcm", emptyKey.clone(), emptyIv.clone());
    ec.setAAD("header-only");
    const emptyCt = ec.final();
    const emptyTag = ec.getAuthTag();
    assert(emptyCt.length === 0, "empty plaintext ciphertext length");
    assert(emptyTag.length === 16, "empty plaintext tag length");
    let ed = createDecipheriv("aes-256-gcm", emptyKey, emptyIv);
    ed.setAAD("header-only");
    ed.setAuthTag(emptyTag);
    assert(ed.final().length === 0, "empty plaintext decrypt length");
  } catch (e) {
    panic(`unexpected AEAD cipher error: ${e.message}`);
  }
});

test("createCipheriv and createDecipheriv reject tampered data, bad lengths, and unsupported algorithms", () => {
  const key = randomBytes(32);
  const iv = randomBytes(12);

  // Unsupported algorithm
  let threw = false;
  try {
    const _c = createCipheriv("aes-128-cbc", key.clone(), iv.clone());
  } catch (e) {
    threw = e.message.includes("Unsupported cipher algorithm");
  }
  assert(threw, "unsupported algorithm rejected");

  // Bad key length
  threw = false;
  try {
    const _c = createCipheriv("aes-256-gcm", randomBytes(16), iv.clone());
  } catch (e) {
    threw = e.message.includes("32-byte key");
  }
  assert(threw, "bad key length rejected");

  // Bad IV length
  threw = false;
  try {
    const _c = createDecipheriv(
      "chacha20-poly1305",
      key.clone(),
      randomBytes(16),
    );
  } catch (e) {
    threw = e.message.includes("12-byte IV");
  }
  assert(threw, "bad IV length rejected");

  // Bad authTagLength option
  threw = false;
  try {
    const _c = createCipheriv("aes-256-gcm", key.clone(), iv.clone(), {
      authTagLength: 12,
    });
  } catch (e) {
    threw = e.message.includes("16-byte authTagLength");
  }
  assert(threw, "bad authTagLength option rejected");

  // Seal a valid message to test tampering failures
  let ct: u8[] = [];
  let tag: u8[] = [];
  try {
    let c = createCipheriv("aes-256-gcm", key.clone(), iv.clone());
    c.setAAD("aad-value");
    const a = c.update("top secret");
    const b = c.final();
    ct = Buffer.concat([a, b]);
    tag = c.getAuthTag();
  } catch (e) {
    panic(`setup seal failed: ${e.message}`);
  }

  // Tampered ciphertext
  let badCt = ct.clone();
  badCt[0] = badCt[0] ^ 1;
  threw = false;
  try {
    let d = createDecipheriv("aes-256-gcm", key.clone(), iv.clone());
    d.setAAD("aad-value");
    d.setAuthTag(tag.clone());
    d.update(badCt);
    const _p = d.final();
  } catch (e) {
    threw = e instanceof DecryptError;
  }
  assert(threw, "tampered ciphertext throws DecryptError");

  // Tampered tag
  let badTag = tag.clone();
  badTag[15] = badTag[15] ^ 0x80;
  threw = false;
  try {
    let d = createDecipheriv("aes-256-gcm", key.clone(), iv.clone());
    d.setAAD("aad-value");
    d.setAuthTag(badTag);
    d.update(ct.clone());
    const _p = d.final();
  } catch (e) {
    threw = e instanceof DecryptError;
  }
  assert(threw, "tampered auth tag throws DecryptError");

  // Tampered AAD
  threw = false;
  try {
    let d = createDecipheriv("aes-256-gcm", key.clone(), iv.clone());
    d.setAAD("wrong-aad");
    d.setAuthTag(tag.clone());
    d.update(ct.clone());
    const _p = d.final();
  } catch (e) {
    threw = e instanceof DecryptError;
  }
  assert(threw, "tampered AAD throws DecryptError");

  // Missing auth tag
  threw = false;
  try {
    let d = createDecipheriv("aes-256-gcm", key.clone(), iv.clone());
    d.setAAD("aad-value");
    d.update(ct);
    const _p = d.final();
  } catch (e) {
    threw = e instanceof DecryptError;
  }
  assert(threw, "missing auth tag throws DecryptError");

  // Bad auth tag length on setAuthTag
  threw = false;
  try {
    let d = createDecipheriv("aes-256-gcm", key.clone(), iv.clone());
    d.setAuthTag(randomBytes(12));
  } catch (e) {
    threw = e.message.includes("16 bytes");
  }
  assert(threw, "bad setAuthTag length rejected");

  // getAuthTag before final
  threw = false;
  try {
    let c = createCipheriv("aes-256-gcm", key, iv);
    const _t = c.getAuthTag();
  } catch (e) {
    threw = e.message.includes("after final()");
  }
  assert(threw, "getAuthTag before final rejected");
});
