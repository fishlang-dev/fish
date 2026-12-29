// case: crypto_uuid
// expect: true true
// Each UUID is 36 lowercase hex digits and dashes, version 4 and variant 10, and 1000 are distinct.
function isUuid(s: string): boolean {
  if (s.length !== 36) return false;
  for (let i = 0; i < 36; i++) {
    const c = s.charCodeAt(i);
    const dash = i === 8 || i === 13 || i === 18 || i === 23;
    if (dash !== (c === 45)) return false;
    if (!dash && !((c >= 48 && c <= 57) || (c >= 97 && c <= 102))) return false;
  }
  return s[14] === "4" && "89ab".includes(s[19]);
}
function main() {
  let seen = new Set<string>();
  let valid = true;
  for (let i = 0; i < 1000; i++) {
    const id = crypto.randomUUID();
    if (!isUuid(id)) valid = false;
    seen.add(id);
  }
  console.log(valid, seen.size === 1000);
}
// case: crypto_fill
// expect: true 65536 true 0
// getRandomValues fills the array in place and gives it back; 65536 bytes hold every byte value.
function main() {
  let bytes: u8[] = new Array(65536).fill(0 as u8);
  const length = crypto.getRandomValues(bytes).length;
  let counts: i64[] = new Array(256).fill(0);
  for (const b of bytes) counts[b as usize] += 1;
  let none: u8[] = [];
  crypto.getRandomValues(none);
  console.log(counts.every((n) => n > 0), length, bytes.length === 65536, none.length);
}
// case: crypto_imports
// expect: 16 0 true true
import { getRandomValues, randomBytes, randomUUID as uuid } from "node:crypto";
import nodeCrypto from "crypto";
function main() {
  let a = randomBytes(16);
  const before = a.join(",");
  getRandomValues(a);
  console.log(a.length, randomBytes(0).length, a.join(",") !== before, uuid() !== nodeCrypto.randomUUID());
}
// case: crypto_quota
// panic: QuotaExceededError: getRandomValues fills at most 65536 bytes a call, not 65537; fill a larger array in pieces
function main() {
  let bytes: u8[] = new Array(65537).fill(0 as u8);
  crypto.getRandomValues(bytes);
}
// case: crypto_negative_size
// panic: randomBytes takes a size of 0 or more, not -1
function main() {
  console.log(crypto.randomBytes(-1).length);
}
// case: crypto_comptime
// error: 'crypto.randomUUID' can't run while compiling; its value would be fixed into the program
function id(): string { return crypto.randomUUID(); }
const ID = comptime id();
function main() { console.log(ID); }
// case: crypto_own_names_in_comptime
// expect: mine 3
// A program's own functions named like std's run while compiling as any function does.
function randomUUID(): string { return "mine"; }
function randomBytes(n: i64): i64 { return n; }
const ID = comptime randomUUID();
const N = comptime randomBytes(3);
function main() { console.log(ID, N); }
// case: crypto_unknown_member
// error: 'std:crypto' has no export named 'createCipheriv'
import crypto from "node:crypto";
function main() {
  console.log(crypto.createCipheriv("aes-256-gcm"));
}
// case: crypto_sha
// expect: a9993e364706816aba3e25717850c26c9cd0d89d
// expect: da39a3ee5e6b4b0d3255bfef95601890afd80709
// expect: 84983e441c3bd26ebaae4aa1f95129e5e54670f1
// expect: 34aa973cd4c4daa4f61eeb2bdbad27316534016f
// expect: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
// expect: e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
// expect: 248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1
// expect: cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0
// expect: 20 32 true
// FIPS 180's vectors: "abc", the empty message, the 448-bit message, and a million "a"s.
function main() {
  const two = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
  const million = new TextEncoder().encode("a".repeat(1000000));
  console.log(crypto.sha1("abc").toHex());
  console.log(crypto.sha1("").toHex());
  console.log(crypto.sha1(two).toHex());
  console.log(crypto.sha1(million.clone()).toHex());
  console.log(crypto.sha256("abc").toHex());
  console.log(crypto.sha256([]).toHex());
  console.log(crypto.sha256(two).toHex());
  console.log(crypto.sha256(million).toHex());
  console.log(crypto.sha1("x").length, crypto.sha256("x").length, crypto.sha256("é").toHex() === crypto.sha256(new TextEncoder().encode("é")).toHex());
}
// case: crypto_hmac
// expect: b617318655057264e28bc0b6fb378c8ef146be00
// expect: effcdf6ae5eb2fa2d27416d5f184df9c259a7c79
// expect: aa4ae5e15272d00e95705637ce8a3b55ed402112
// expect: b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7
// expect: 5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843
// expect: 60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54
// expect: 20 32
// RFC 2202's cases 1, 2 and 6 for SHA-1 and RFC 4231's cases 1, 2 and 6 for SHA-256; case 6 keys
// are longer than a block, so they're hashed first.
function main() {
  const key: u8[] = new Array(20).fill(0x0b as u8);
  const long: u8[] = new Array(80).fill(0xaa as u8);
  const longer: u8[] = new Array(131).fill(0xaa as u8);
  console.log(crypto.hmac("sha1", key.clone(), "Hi There").toHex());
  console.log(crypto.hmac("sha1", "Jefe", "what do ya want for nothing?").toHex());
  console.log(crypto.hmac("sha1", long, "Test Using Larger Than Block-Size Key - Hash Key First").toHex());
  console.log(crypto.hmac("sha256", key, "Hi There").toHex());
  console.log(crypto.hmac("sha256", "Jefe", new TextEncoder().encode("what do ya want for nothing?")).toHex());
  console.log(crypto.hmac("sha256", longer, "Test Using Larger Than Block-Size Key - Hash Key First").toHex());
  console.log(crypto.hmac("sha1", "", "").length, crypto.hmac("sha256", [], []).length);
}
// case: crypto_hash
// expect: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
// expect: qZk+NkcGgWq6PiVxeFDCbJzQ2J0=
// expect: 47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU true
// Node's crypto.hash: hex by default, then base64, and unpadded base64url, here as imports.
import { hash, sha256 } from "node:crypto";
function main() {
  console.log(hash("sha256", "abc"));
  console.log(hash("sha1", new TextEncoder().encode("abc"), "base64"));
  console.log(hash("sha256", "", "base64url"), hash("sha256", "x", "hex") === sha256("x").toHex());
}
// case: crypto_hash_algorithm
// error: argument of type '"md5"' is not assignable to parameter of type
import { hash } from "node:crypto";
function main() {
  console.log(hash("md5", "abc"));
}
// case: crypto_block_edges
// expect: 55 c1c8bbdc22796e28c0e15163d20899b65621d65a 9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318
// expect: 56 c2db330f6083854c99d4b5bfb6e8f29f201be699 b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a
// expect: 63 03f09f5b158a7a8cdad920bddc29b81c18a551f5 7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34
// expect: 64 0098ba824b5c16427bd7a1122a5a442a25ec644d ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb
// expect: 65 11655326c708d70319be2610e8a57d9a5b959d3b 635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0
// expect: 64 9c6d8ea88eaae0dda58c8f4a0f8e9a190edc28e4 ce3c639dcb9d8baae5d44c3b8b5e233faab4d1860e07489af5c84f213998bd79
// expect: 65 349e9189de217e47242c1aaa2acfe9084d584f3f c2b9a0a013df029c7d812c5ac18388feef0194ee64fcc5f321d149c06137caa3
// Messages around where the length no longer fits the last block, and HMAC keys of exactly one
// block and one byte more, which is hashed; expected values are node:crypto's.
function main() {
  for (const n of [55, 56, 63, 64, 65]) {
    const data: u8[] = new Array(n).fill(0x61 as u8);
    console.log(n, crypto.sha1(data.clone()).toHex(), crypto.sha256(data).toHex());
  }
  for (const n of [64, 65]) {
    const key: u8[] = new Array(n).fill(0xaa as u8);
    console.log(n, crypto.hmac("sha1", key.clone(), "x").toHex(), crypto.hmac("sha256", key, "x").toHex());
  }
}
// case: crypto_create_hash
// expect: ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
// expect: da39a3ee5e6b4b0d3255bfef95601890afd80709 47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=
// expect: ID0eXO3S0Y-MWjvv8L2cHry5cJffyyiMRrAMkif94sA
// expect: f0f06edc45a0697855c766dd91a235f449aaa384
import { createHash, createHmac } from "node:crypto";
function main() {
  console.log(createHash("sha256").update("ab").update(new TextEncoder().encode("c")).digest("hex"));
  let h = createHash("sha1");
  h.update("");
  console.log(h.digest("hex"), createHash("sha256").digest("base64"));
  console.log(createHmac("sha256", "key").update("The quick brown fox").digest("base64url"));
  console.log(createHmac("sha1", "k".repeat(100)).update("x").digest("hex"));
}
// case: crypto_hash_class
// expect: true true
// expect: true true
// 'new Hash' takes what createHash and createHmac do, and a copy goes on apart from its original.
import { createHash, createHmac, Hash } from "node:crypto";
function main() {
  console.log(
    new Hash("sha384").update("ab").digest("hex") === createHash("sha384").update("ab").digest("hex"),
    new Hash("sha1", "key").update("ab").digest("hex") === createHmac("sha1", "key").update("ab").digest("hex"),
  );
  let mac = new Hash("sha512", "key");
  mac.update("a");
  let copy = mac.copy();
  copy.update("b");
  console.log(
    copy.digest("hex") === createHmac("sha512", "key").update("ab").digest("hex"),
    mac.digest("hex") === createHmac("sha512", "key").update("a").digest("hex"),
  );
}
// case: crypto_hash_class_state
// error: expected 1-2 arguments, but got 3
// The state C reads is the runtime's own, never one a program gives.
import { Hash } from "node:crypto";
function main() {
  let h = new Hash(0, [1], [1, 2, 3]);
  h.update("abc");
}
// case: crypto_create_hash_pieces
// expect: true true true
// expect: true true
// A message of every length up to two blocks and more, split at every place, hashes as it does
// whole, and a digest leaves the hash taking more.
import { createHash, createHmac, hmac, sha1, sha256 } from "node:crypto";
function main() {
  let same = [true, true, true];
  for (let n = 0; n < 140; n++) {
    let data: u8[] = [];
    for (let i = 0; i < n; i++) data.push((i * 7 + 3) as u8);
    const one = sha256(data.clone()).toHex();
    const two = sha1(data.clone()).toHex();
    const mac = hmac("sha256", "key", data.clone()).toHex();
    for (let k = 0; k <= n; k++) {
      if (createHash("sha256").update(data.slice(0, k)).update(data.slice(k)).digest("hex") !== one) same[0] = false;
      if (createHash("sha1").update(data.slice(0, k)).update(data.slice(k)).digest("hex") !== two) same[1] = false;
      if (createHmac("sha256", "key").update(data.slice(0, k)).update(data.slice(k)).digest("hex") !== mac) same[2] = false;
    }
  }
  console.log(same[0], same[1], same[2]);
  let h = createHash("sha256");
  h.update("ab");
  const first = h.digest("hex");
  h.update("c");
  let m = createHmac("sha1", "k");
  m.update("ab");
  const mac = m.digest("hex");
  m.update("c");
  console.log(first === sha256("ab").toHex() && h.digest("hex") === sha256("abc").toHex(), mac === hmac("sha1", "k", "ab").toHex() && m.digest("hex") === hmac("sha1", "k", "abc").toHex());
}
// case: crypto_hash_raw
// expect: 32 ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad true
// expect: copy: bef57ec7f53a6d40beb640a780a639c83bc29ac8a9816f1fc6c5c6dcd93c4721 ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
// expect: hmac copy: true true
// digest() with no encoding gives the raw bytes as a Buffer; copy() goes on from what a hash or an
// HMAC has been fed, apart from it.
import { createHash, createHmac, hmac } from "node:crypto";

function main() {
  const raw: Buffer = createHash("sha256").update("abc").digest();
  console.log(raw.length, raw.toString("hex"), raw.toString("hex") === createHash("sha256").update("abc").digest("hex"));
  let h = createHash("sha256");
  h.update("abc");
  let c = h.copy();
  c.update("def");
  console.log("copy:", c.digest("hex"), h.digest("hex"));
  let m = createHmac("sha1", "k");
  m.update("ab");
  let mc = m.copy();
  mc.update("c");
  console.log("hmac copy:", mc.digest("hex") === hmac("sha1", "k", "abc").toHex(), m.digest("hex") === hmac("sha1", "k", "ab").toHex());
}
// case: crypto_timing_safe_equal
// expect: true false false true
import { timingSafeEqual } from "crypto";
function main() {
  const a = new TextEncoder().encode("secret");
  console.log(
    timingSafeEqual(a, new TextEncoder().encode("secret")),
    timingSafeEqual(a, new TextEncoder().encode("secreT")),
    timingSafeEqual(a, new TextEncoder().encode("Secret")),
    timingSafeEqual([], []),
  );
}
// case: crypto_timing_safe_equal_lengths
// panic: RangeError: timingSafeEqual takes arrays of the same length, not 2 and 3
import { timingSafeEqual } from "crypto";
function main() {
  const a: u8[] = [1, 2];
  const b: u8[] = [1, 2, 3];
  console.log(timingSafeEqual(a, b));
}
// case: crypto_random_int
// expect: true true true true true
import { randomInt } from "crypto";
function main() {
  let seen = new Set<i64>();
  let inRange = true;
  for (let i = 0; i < 2000; i++) {
    const n = randomInt(3, 7);
    if (n < 3 || n >= 7) inRange = false;
    seen.add(n);
  }
  let below = true;
  for (let i = 0; i < 200; i++) {
    const n = randomInt(5);
    if (n < 0 || n >= 5) below = false;
  }
  const neg = randomInt(-10, -9);
  const wide = randomInt(0, 281474976710655);
  console.log(inRange, seen.size === 4, below, neg === -10, wide >= 0 && wide < 281474976710655);
}
// case: crypto_random_int_order
// panic: RangeError: randomInt's max must be greater than its min, not 3 with min 3
import { randomInt } from "crypto";
function main() {
  console.log(randomInt(3, 3));
}
// case: crypto_random_int_range
// panic: RangeError: randomInt's max - min must be less than 2^48, not 281474976710656
function main() {
  console.log(crypto.randomInt(0, 281474976710656));
}
// case: crypto_random_int_safe
// panic: RangeError: randomInt takes safe integers, not 0 and 9007199254740992
function main() {
  console.log(crypto.randomInt(9007199254740992));
}
// case: crypto_random_int_comptime
// error: 'crypto.randomInt' can't run while compiling; its value would be fixed into the program
function roll(): i64 { return crypto.randomInt(6); }
const ROLL = comptime roll();
function main() {
  console.log(ROLL);
}
// case: crypto_decrypt_vectors
// expect: Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.
// expect: d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39
// RFC 8439's ChaCha20-Poly1305 example and the AES-256-GCM case of the GCM specification, each
// as a nonce, the ciphertext and the tag, open with their keys and associated data.
import { DecryptError } from "node:crypto";
function main(): void throws DecryptError | TypeError {
  let key: u8[] = [];
  for (let i = 0x80; i < 0xa0; i++) key.push(i as u8);
  const rfc = u8.fromHex("070000004041424344454647d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691");
  console.log(new TextDecoder().decode(crypto.decrypt("chacha20-poly1305", key, rfc, u8.fromHex("50515253c0c1c2c3c4c5c6c7"))));
  const gcmKey = u8.fromHex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308");
  const gcm = u8.fromHex("cafebabefacedbaddecaf888522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f66276fc6ece0f4e1768cddf8853bb2d551b");
  console.log(crypto.decrypt("aes-256-gcm", gcmKey, gcm, u8.fromHex("feedfacedeadbeeffeedfacedeadbeefabaddad2")).toHex());
}
// case: crypto_encrypt_round_trip
// expect: aes-256-gcm 33 true hello 28 0 true
// expect: chacha20-poly1305 33 true hello 28 0 true
// Each seal has a fresh nonce, so the same message twice differs; empty data and a megabyte both open.
import { decrypt, encrypt, DecryptError, type AeadAlgorithm } from "node:crypto";
function main(): void throws DecryptError {
  const algorithms: AeadAlgorithm[] = ["aes-256-gcm", "chacha20-poly1305"];
  for (const algorithm of algorithms) {
    const key = crypto.randomBytes(32);
    const a = encrypt(algorithm, key, "hello", "user 7");
    const b = encrypt(algorithm, key, "hello", "user 7");
    const empty = encrypt(algorithm, key, "");
    const big: u8[] = new Array(1000000).fill(7 as u8);
    const opened = decrypt(algorithm, key, encrypt(algorithm, key, big));
    console.log(algorithm, a.length, a.toHex() !== b.toHex(), new TextDecoder().decode(decrypt(algorithm, key, a, "user 7")), empty.length, decrypt(algorithm, key, empty).length, opened.length === 1000000 && opened.every((x) => x === 7));
  }
}
// case: crypto_decrypt_refuses
// expect: other aad: DecryptError
// expect: changed byte: DecryptError
// expect: other key: DecryptError
// expect: other algorithm: DecryptError
// expect: too short: the sealed data is 27 bytes, shorter than a nonce and a tag; it wasn't made by encrypt
function attempt(what: string, sealed: Ref<u8[]>, key: Ref<u8[]>, algorithm: "aes-256-gcm" | "chacha20-poly1305", aad: string) {
  try {
    const _ = crypto.decrypt(algorithm, key, sealed, aad);
    console.log(what + ": opened");
  } catch (e) {
    console.log(what + ": " + (what === "too short" ? e.message : e.name));
  }
}
function main() {
  const key = crypto.randomBytes(32);
  const sealed = crypto.encrypt("aes-256-gcm", key, "secret", "a");
  attempt("other aad", sealed, key, "aes-256-gcm", "b");
  let changed = sealed.clone();
  changed[14] = changed[14] ^ 1;
  attempt("changed byte", changed, key, "aes-256-gcm", "a");
  attempt("other key", sealed, crypto.randomBytes(32), "aes-256-gcm", "a");
  attempt("other algorithm", sealed, key, "chacha20-poly1305", "a");
  attempt("too short", sealed.slice(0, 27), key, "aes-256-gcm", "a");
}
// case: crypto_encrypt_key_length
// panic: encrypt takes a 32-byte key for chacha20-poly1305, not 16 bytes; make one with crypto.randomBytes(32)
function main() {
  console.log(crypto.encrypt("chacha20-poly1305", crypto.randomBytes(16), "x").length);
}
// case: crypto_encrypt_comptime
// error: 'crypto.encrypt' can't run while compiling; its value would be fixed into the program
function sealed(): u8[] {
  const key: u8[] = [0 as u8];
  return crypto.encrypt("aes-256-gcm", key, "x");
}
const SEALED = comptime sealed();
function main() { console.log(SEALED.length); }
// case: crypto_sign_ed25519
// expect: ed25519 private public 64
// expect: true false false
// expect: true
// Node's generateKeyPairSync, sign and verify; a private key verifies as its public half.
import { generateKeyPairSync, sign, verify } from "node:crypto";
function main() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const sig = sign(null, "hello", privateKey);
  console.log(publicKey.asymmetricKeyType, privateKey.type, publicKey.type, sig.length);
  let changed = sig.clone();
  changed[0] = changed[0] ^ 1;
  console.log(verify(null, "hello", publicKey, sig), verify(null, "hellp", publicKey, sig), verify(null, "hello", publicKey, changed));
  console.log(verify(null, new TextEncoder().encode("hello"), privateKey, sig));
}
// case: crypto_sign_rfc8032
// expect: e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b
// expect: -----BEGIN PRIVATE KEY-----
// expect: MC4CAQAwBQYDK2VwBCIEIJ1hsZ3v/VpguoRK9JLsLMREScVpezJpGXA7rAMcrn9g
// expect: -----END PRIVATE KEY-----
// expect: {"kty":"OKP","crv":"Ed25519","x":"11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"}
// expect: true
// RFC 8032's first Ed25519 vector, the empty message, from its key as a JWK.
import { createPrivateKey, createPublicKey, sign, verify, KeyError } from "node:crypto";
function main(): void throws KeyError {
  const key = createPrivateKey({ key: { kty: "OKP", crv: "Ed25519", x: "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo", d: "nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A" }, format: "jwk" });
  const none: u8[] = [];
  const sig = sign(null, none.clone(), key);
  console.log(sig.toHex());
  process.stdout.write(key.export({ format: "pem" }));
  const pub = createPublicKey(key);
  console.log(JSON.stringify(pub.export({ format: "jwk" })));
  console.log(verify(null, none, pub, sig));
}
// case: crypto_sign_ec
// expect: ec true false
// expect: EC P-256 true
// expect: true true
// ECDSA on P-256 over SHA-256, its signature DER as Node gives it, and its keys through JWK and PEM.
import { createPrivateKey, createPublicKey, generateKeyPairSync, sign, verify, KeyError } from "node:crypto";
function main(): void throws KeyError {
  const pair = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const sig = sign("sha256", "hello", pair.privateKey);
  console.log(pair.publicKey.asymmetricKeyType, verify("sha256", "hello", pair.publicKey, sig), verify("sha256", "hello!", pair.publicKey, sig));
  const jwk = pair.privateKey.export({ format: "jwk" });
  console.log(jwk.kty, jwk.crv, jwk.d !== undefined);
  const back = createPrivateKey({ key: jwk, format: "jwk" });
  const pub = createPublicKey(pair.publicKey.export({ format: "pem" }));
  console.log(back.export({ format: "pem" }) === pair.privateKey.export({ format: "pem" }), verify("sha256", "x", pub, sign("sha256", "x", back)));
}
// case: crypto_sign_pem
// expect: ec private true
// expect: public true
// A SEC 1 EC private key, an SPKI public key, and a public key read from a private one.
import { createPrivateKey, createPublicKey, sign, verify, KeyError } from "node:crypto";
const PRIVATE = `-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIGTq8bAFzFJvXEHS+JUXItHcTBAez7zQWzD3EzVvSwDfoAoGCCqGSM49
AwEHoUQDQgAEpNolD/T+SZaFGOWkILojJ1Vso6YSbv+VVsbskYzRoqbRS66js/fz
w+G872lWd6PxMUFK94HnOmIIWo172ASXjg==
-----END EC PRIVATE KEY-----
`;
const PUBLIC = `-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEpNolD/T+SZaFGOWkILojJ1Vso6YS
bv+VVsbskYzRoqbRS66js/fzw+G872lWd6PxMUFK94HnOmIIWo172ASXjg==
-----END PUBLIC KEY-----
`;
function main(): void throws KeyError {
  const key = createPrivateKey(PRIVATE);
  const pub = createPublicKey(PUBLIC);
  console.log(key.asymmetricKeyType, key.type, verify("sha256", "x", pub, sign("sha256", "x", key)));
  const half = createPublicKey(PRIVATE);
  console.log(half.type, half.export({ format: "pem" }) === PUBLIC);
}
// case: crypto_sign_bad_keys
// expect: createPrivateKey reads an unencrypted PEM private key on Ed25519 or P-256, and this isn't one
// expect: createPublicKey reads a PEM public or unencrypted private key on Ed25519 or P-256, and this isn't one
// expect: the JWK isn't a valid Ed25519 key: its private part doesn't match x
// expect: the JWK's 'y' isn't 32 bytes of base64url
// expect: createPublicKey reads JWKs of kty OKP on Ed25519 or EC on P-256, not EC on P-384
import { createPrivateKey, createPublicKey, generateKeyPairSync } from "node:crypto";
function main() {
  try { createPrivateKey("-----BEGIN PUBLIC KEY-----\n-----END PUBLIC KEY-----\n"); } catch (e) { console.log(e.message); }
  try { createPublicKey("not a key"); } catch (e) { console.log(e.message); }
  let jwk = generateKeyPairSync("ed25519").privateKey.export({ format: "jwk" });
  const other = generateKeyPairSync("ed25519").publicKey.export({ format: "jwk" }).x;
  jwk.x = other.clone();
  try { createPrivateKey({ key: jwk, format: "jwk" }); } catch (e) { console.log(e.message); }
  try { createPublicKey({ key: { kty: "EC", crv: "P-256", x: other }, format: "jwk" }); } catch (e) { console.log(e.message); }
  try { createPublicKey({ key: { kty: "EC", crv: "P-384", x: "" }, format: "jwk" }); } catch (e) { console.log(e.message); }
}
// case: crypto_sign_ed25519_algorithm
// panic: sign with an Ed25519 key takes null for the algorithm
import { generateKeyPairSync, sign } from "node:crypto";
function main() {
  sign("sha256", "x", generateKeyPairSync("ed25519").privateKey);
}
// case: crypto_sign_public_key
// panic: sign takes a private key, and this one is public
import { generateKeyPairSync, sign } from "node:crypto";
function main() {
  sign(null, "x", generateKeyPairSync("ed25519").publicKey);
}
// case: crypto_keygen_curve
// panic: generateKeyPairSync makes EC keys on P-256 only
function main() {
  crypto.generateKeyPairSync("ec", { namedCurve: "secp256k1" });
}
// case: crypto_keygen_comptime
// error: 'crypto.generateKeyPairSync' can't run while compiling; its value would be fixed into the program
const PAIR = comptime crypto.generateKeyPairSync("ed25519");
function main() {
  console.log(PAIR.publicKey.type);
}
// case: crypto_pbkdf2_rfc6070
// expect: 0c60c80f961f0e71f3a9b524af6012062fe037a6
// expect: ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957
// expect: 4b007901b765489abead49d926f721d065a429c1
// expect: 3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038
// expect: 56fa6aa75548099dcc37d7f03425e0c3
// expect: 0
import { pbkdf2Sync } from "node:crypto";
function main() {
  console.log(pbkdf2Sync("password", "salt", 1, 20, "sha1").toHex());
  console.log(pbkdf2Sync("password", "salt", 2, 20, "sha1").toHex());
  console.log(pbkdf2Sync("password", "salt", 4096, 20, "sha1").toHex());
  console.log(pbkdf2Sync("passwordPASSWORDpassword", "saltSALTsaltSALTsaltSALTsaltSALTsalt", 4096, 25, "sha1").toHex());
  console.log(pbkdf2Sync("pass\0word", "sa\0lt", 4096, 16, "sha1").toHex());
  console.log(pbkdf2Sync("", "", 1, 0, "sha512").length);
}
// case: crypto_pbkdf2_rfc7914
// expect: 55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783
// expect: 4ddcd8f60b98be21830cee5ef22701f9641a4418d04c0414aeff08876b34ab56a1d425a1225833549adb841b51c9b3176a272bdebba1d078478f62b397f33c8d
async function main() {
  console.log(crypto.pbkdf2Sync(new TextEncoder().encode("passwd"), "salt", 1, 64, "sha256").toHex());
  const key = await crypto.pbkdf2("Password", "NaCl", 80000, 64, "sha256");
  console.log(key.toHex());
}
// case: crypto_hkdf_rfc5869
// expect: 3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865
// expect: b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87
// expect: 8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8
// expect: 085a01ea1b10f36933068b56efa5ad81a4f14b822f5b091568a9cdd4f155fda2c22e422478d305f3f896
// expect: 2c91117204d745f3500d636a62f64f0ab3bae548aa53d423b0d1f27ebba6f5e5673a081d70cce7acfc48
// expect: 12240
import { hkdf, hkdfSync } from "node:crypto";
function range(from: i64, to: i64): u8[] {
  let out: u8[] = [];
  for (let i = from; i <= to; i++) out.push(i as u8);
  return out;
}
function fill(b: i64, n: i64): u8[] {
  return new Array(n).fill(b as u8);
}
async function main() {
  console.log(hkdfSync("sha256", fill(0x0b, 22), range(0, 12), range(0xf0, 0xf9), 42).toHex());
  console.log(hkdfSync("sha256", range(0, 0x4f), range(0x60, 0xaf), range(0xb0, 0xff), 82).toHex());
  console.log(hkdfSync("sha256", fill(0x0b, 22), "", "", 42).toHex());
  console.log(hkdfSync("sha1", fill(0x0b, 11), range(0, 12), range(0xf0, 0xf9), 42).toHex());
  const key = await hkdf("sha1", fill(0x0c, 22), "", "", 42);
  console.log(key.toHex());
  console.log(hkdfSync("sha384", "k", "s", "i", 255 * 48).length);
}
// case: crypto_pbkdf2_iterations
// panic: RangeError: pbkdf2 takes iterations from 1 to 2147483647, not 0
function main() {
  console.log(crypto.pbkdf2Sync("p", "s", 0, 16, "sha256").length);
}
// case: crypto_hkdf_keylen
// panic: RangeError: hkdf with sha256 derives at most 8160 bytes, 255 times the digest's size, not 8161
function main() {
  console.log(crypto.hkdfSync("sha256", "k", "s", "i", 8161).length);
}
// case: crypto_hkdf_info
// panic: RangeError: hkdf takes info of at most 1024 bytes, not 1025
function main() {
  console.log(crypto.hkdfSync("sha256", "k", "s", "x".repeat(1025), 16).length);
}
// case: crypto_sha512
// expect: cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7
// expect: 3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==
// expect: cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e
// expect: f54480689c6b0b11d0303285d9a81b21a93bca6ba5a1b4472765dca4da45ee328082d469c650cd3b61b16d3266ab8ced
// expect: 5dae5376254eb7e2a597dd477c26992f725a000cdd350781903a923fbff96fd1a2a2946418030bf3318fbca002b249d0fe83bb1ea4a53ca9516fa854290d525e
// expect: a8acbd33779538fe87a8f23a338596ff7e433563f15ad58bad507b9556d1b83f9b027f113296c45436dfee6233cc041177e2eaa5f1d5b32cc92694206104b5b5
import { createHash, hash, sha384, sha512 } from "node:crypto";
function main() {
  console.log(hash("sha384", "abc"));
  console.log(hash("sha512", "abc", "base64"));
  console.log(sha512("").toHex());
  console.log(sha384("a".repeat(1000)).toHex());
  let h = createHash("sha512");
  h.update("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq").update("rstu");
  let c = h.copy();
  console.log(h.digest("hex"));
  console.log(c.update("vw").digest("hex"));
}
// case: crypto_hmac_sha512
// expect: afd03944d84895626b0825f4ab46907f15f9dadbe4101ec682aa034c7cebc59cfaea9ea9076ede7f4af152e8b2fa9cb6
// expect: 87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854
// expect: 80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598
// expect: 4ece084485813e9088d2c63a041bc5b44f9ef1012a2b588f3cd11f05033ac4c60c2ef6ab4030fe8296248df163f44952
import { createHmac, hmac } from "node:crypto";
function main() {
  const key: u8[] = new Array(20).fill(0x0b as u8);
  console.log(hmac("sha384", key.clone(), "Hi There").toHex());
  console.log(createHmac("sha512", key).update("Hi ").update("There").digest("hex"));
  const longKey: u8[] = new Array(131).fill(0xaa as u8);
  const m = "Test Using Larger Than Block-Size Key - Hash Key First";
  console.log(hmac("sha512", longKey.clone(), m).toHex());
  console.log(createHmac("sha384", longKey).update(m).digest("hex"));
}
// case: crypto_uuid_v7
// expect: 36 7 true true true
// expect: true 10000
// A version 7 UUID starts with the current time in milliseconds; ones made in a row, mostly in the
// same millisecond, are strictly increasing and distinct.
import { randomUUIDv7 } from "node:crypto";
function main() {
  const before = Date.now();
  const id = crypto.randomUUIDv7();
  const after = Date.now();
  const ms = parseInt(id.slice(0, 8) + id.slice(9, 13), 16)!;
  console.log(id.length, id[14], "89ab".includes(id[19]), ms >= before && ms <= after, id === id.toLowerCase());
  let ids: string[] = [];
  for (let i = 0; i < 10000; i++) ids.push(i % 2 === 0 ? randomUUIDv7() : Bun.randomUUIDv7());
  let increasing = true;
  for (let i: usize = 1; i < ids.length; i++) if (!(ids[i - 1] < ids[i])) increasing = false;
  console.log(increasing, new Set(ids).size);
}
// case: crypto_uuid_v7_tasks
// expect: true true 20000
// Tasks on several threads share one sequence: each task's UUIDs increase, and none repeats.
async function make(n: i64): Promise<string[]> {
  let out: string[] = [];
  for (let i = 0; i < n; i++) out.push(crypto.randomUUIDv7());
  return out;
}
function increasing(ids: Ref<string[]>): boolean {
  for (let i: usize = 1; i < ids.length; i++) if (!(ids[i - 1] < ids[i])) return false;
  return true;
}
async function main(): Promise<void> {
  const a = spawn(make(10000));
  const b = spawn(make(10000));
  const ra = await a;
  const rb = await b;
  let all = new Set<string>();
  for (const id of ra) all.add(id);
  for (const id of rb) all.add(id);
  console.log(increasing(ra), increasing(rb), all.size);
}
// case: crypto_uuid_v7_comptime
// error: 'crypto.randomUUIDv7' can't run while compiling; its value would be fixed into the program
function id(): string { return crypto.randomUUIDv7(); }
const ID = comptime id();
function main() { console.log(ID); }
// case: crypto_random_int_unbiased
// Rejection sampling keeps randomInt uniform when 2^48 is not a multiple of the range.
// expect: unbiased true
import { randomInt } from "crypto";

function main() {
  const max: i64 = 187649984473771;
  const split: i64 = 93824992236885;
  let low = 0;
  for (let i = 0; i < 2000; i++) {
    if (randomInt(0, max) < split) low++;
  }
  console.log("unbiased", low >= 850 && low <= 1150);
}
