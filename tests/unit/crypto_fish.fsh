// Unit tests for pure-Fish constant-time cryptographic primitives against
// official RFC, NIST, and Wycheproof test vectors (including malformed edge cases).

import {
  aesEncryptBlock,
  aesGcmOpen,
  aesGcmSeal,
  bigModPow,
  chacha20Block,
  chacha20Poly1305Open,
  chacha20Poly1305Seal,
  chacha20Xor,
  ctEqBytes,
  ctZeroize,
  ed25519PublicKey,
  ed25519Sign,
  ed25519Verify,
  fishHkdf,
  fishHkdfExpand,
  fishHkdfExtract,
  fishHmac,
  fishPbkdf2,
  fishSha1,
  fishSha256,
  fishSha384,
  fishSha3_256,
  fishSha3_512,
  fishSha512,
  KeccakState,
  p256Ecdh,
  p256PublicKey,
  p256Sign,
  p256SignDigest,
  p256Verify,
  p256VerifyDigest,
  poly1305Mac,
  rsaVerifyPkcs1v15,
  rsaVerifyPss,
  Sha1State,
  Sha256State,
  Sha512State,
  x25519,
  x25519PublicKey,
  x25519SharedSecret,
} from "../../src/std/modules/crypto_fish.fsh";
import { same } from "./support.fsh";

function fromHex(hex: string): u8[] {
  try {
    return Uint8Array.fromHex(hex);
  } catch (e) {
    assert(false, "invalid test hex: " + hex);
    return [];
  }
}

function toHex(bytes: Ref<u8[]>): string {
  return bytes.toHex();
}

function utf8(s: string): u8[] {
  return new TextEncoder().encode(s);
}

// ============================================================================
// 1. Constant-time helpers
// ============================================================================

test("constant-time byte comparison and zeroization", () => {
  const a = fromHex("0102030405060708");
  const b = fromHex("0102030405060708");
  const cFirst = fromHex("0002030405060708");
  const cLast = fromHex("0102030405060709");
  const cShort = fromHex("01020304");

  assert(ctEqBytes(a, b), "identical arrays must compare equal");
  assert(!ctEqBytes(a, cFirst), "first-byte difference must return false");
  assert(!ctEqBytes(a, cLast), "last-byte difference must return false");
  assert(!ctEqBytes(a, cShort), "different lengths must return false");

  let secret = fromHex("deadbeefcafebabe");
  ctZeroize(secret);
  same(toHex(secret), "0000000000000000", "ctZeroize clears all bytes");
});

// ============================================================================
// 2. Hashes: SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512
// ============================================================================

test("SHA-1 FIPS 180-4 vectors and streaming", () => {
  same(
    toHex(fishSha1(utf8(""))),
    "da39a3ee5e6b4b0d3255bfef95601890afd80709",
    "SHA-1 empty",
  );
  same(
    toHex(fishSha1(utf8("abc"))),
    "a9993e364706816aba3e25717850c26c9cd0d89d",
    "SHA-1 abc",
  );
  same(
    toHex(fishSha1(utf8("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))),
    "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
    "SHA-1 448-bit two-block",
  );

  let st = new Sha1State();
  st.update(utf8("abcdbcdecdef"));
  let copy = st.clone();
  st.update(utf8("defgefghfghighijhijkijkljklmklmnlmnomnopnopq"));
  same(
    toHex(st.digest()),
    "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
    "SHA-1 streaming",
  );
  same(
    toHex(copy.digest()),
    toHex(fishSha1(utf8("abcdbcdecdef"))),
    "SHA-1 clone independent",
  );
});

test("SHA-256 FIPS 180-4 vectors and streaming", () => {
  same(
    toHex(fishSha256(utf8(""))),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    "SHA-256 empty",
  );
  same(
    toHex(fishSha256(utf8("abc"))),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    "SHA-256 abc",
  );
  same(
    toHex(fishSha256(utf8("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
    "SHA-256 two-block",
  );

  let st = new Sha256State();
  st.update(utf8("a"));
  st.update(utf8("b"));
  st.update(utf8("c"));
  same(
    toHex(st.digest()),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    "SHA-256 streaming",
  );
});

test("SHA-384 and SHA-512 FIPS 180-4 vectors", () => {
  same(
    toHex(fishSha384(utf8(""))),
    "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
    "SHA-384 empty",
  );
  same(
    toHex(fishSha384(utf8("abc"))),
    "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
    "SHA-384 abc",
  );
  const long112 =
    "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu";
  same(
    toHex(fishSha384(utf8(long112))),
    "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039",
    "SHA-384 112-byte two-block",
  );

  same(
    toHex(fishSha512(utf8(""))),
    "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
    "SHA-512 empty",
  );
  same(
    toHex(fishSha512(utf8("abc"))),
    "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
    "SHA-512 abc",
  );
  let st512 = new Sha512State(false);
  st512.update(utf8(long112.slice(0, 50)));
  st512.update(utf8(long112.slice(50)));
  same(
    toHex(st512.digest()),
    "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909",
    "SHA-512 112-byte streaming",
  );
});

test("SHA3-256 and SHA3-512 FIPS 202 vectors", () => {
  same(
    toHex(fishSha3_256(utf8(""))),
    "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a",
    "SHA3-256 empty",
  );
  same(
    toHex(fishSha3_256(utf8("abc"))),
    "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532",
    "SHA3-256 abc",
  );
  same(
    toHex(fishSha3_256(utf8("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))),
    "41c0dba2a9d6240849100376a8235e2c82e1b9998a999e21db32dd97496d3376",
    "SHA3-256 448-bit",
  );
  let kst = new KeccakState(136, 32);
  kst.update(utf8("ab"));
  kst.update(utf8("c"));
  same(
    toHex(kst.digest()),
    "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532",
    "SHA3-256 streaming",
  );

  same(
    toHex(fishSha3_512(utf8(""))),
    "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26",
    "SHA3-512 empty",
  );
  same(
    toHex(fishSha3_512(utf8("abc"))),
    "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0",
    "SHA3-512 abc",
  );
});

// ============================================================================
// 3. HMAC, HKDF, PBKDF2
// ============================================================================

test("HMAC RFC 4231 and RFC 2202 vectors", () => {
  // RFC 4231 Test Case 1 (SHA-256)
  same(
    toHex(fishHmac("sha256", fromHex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"), utf8("Hi There"))),
    "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7",
    "HMAC-SHA256 RFC 4231 TC1",
  );
  // RFC 4231 Test Case 2 (Jefe)
  same(
    toHex(fishHmac("sha256", utf8("Jefe"), utf8("what do ya want for nothing?"))),
    "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "HMAC-SHA256 RFC 4231 TC2",
  );
  // RFC 4231 Test Case 6 (key > block size = 131 bytes of 0xaa)
  let longKey: u8[] = new Array(131).fill(0xaa as u8);
  same(
    toHex(
      fishHmac(
        "sha256",
        longKey,
        utf8("Test Using Larger Than Block-Size Key - Hash Key First"),
      ),
    ),
    "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54",
    "HMAC-SHA256 RFC 4231 TC6",
  );
  // RFC 2202 Test Case 2 (HMAC-SHA1)
  same(
    toHex(fishHmac("sha1", utf8("Jefe"), utf8("what do ya want for nothing?"))),
    "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79",
    "HMAC-SHA1 RFC 2202 TC2",
  );
  // RFC 4231 Test Case 2 (HMAC-SHA512)
  same(
    toHex(fishHmac("sha512", utf8("Jefe"), utf8("what do ya want for nothing?"))),
    "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
    "HMAC-SHA512 RFC 4231 TC2",
  );
  // HMAC-SHA3-256 vector
  same(
    toHex(fishHmac("sha3-256", utf8("Jefe"), utf8("what do ya want for nothing?"))),
    "c7d4072e788877ae3596bbb0da73b887c9171f93095b294ae857fbe2645e1ba5",
    "HMAC-SHA3-256",
  );
});

test("HKDF RFC 5869 test cases 1, 3, 4", () => {
  // RFC 5869 Test Case 1 (SHA-256)
  const ikm1 = fromHex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b");
  const salt1 = fromHex("000102030405060708090a0b0c");
  const info1 = fromHex("f0f1f2f3f4f5f6f7f8f9");
  const prk1 = fishHkdfExtract("sha256", salt1, ikm1);
  same(
    toHex(prk1),
    "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5",
    "HKDF TC1 PRK",
  );
  same(
    toHex(fishHkdfExpand("sha256", prk1, info1, 42)),
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
    "HKDF TC1 OKM",
  );

  // RFC 5869 Test Case 3 (zero-length salt & info)
  const empty: u8[] = [];
  same(
    toHex(fishHkdf("sha256", ikm1, empty, empty, 42)),
    "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8",
    "HKDF TC3 zero-length salt/info",
  );

  // RFC 5869 Test Case 4 (SHA-1)
  const ikm4 = fromHex("0b0b0b0b0b0b0b0b0b0b0b");
  same(
    toHex(fishHkdf("sha1", ikm4, salt1, info1, 42)),
    "085a01ea1b10f36933068b56efa5ad81a4f14b822f5b091568a9cdd4f155fda2c22e422478d305f3f896",
    "HKDF TC4 SHA-1",
  );
});

test("PBKDF2 RFC 6070 and HMAC-SHA256 vectors", () => {
  // RFC 6070 SHA-1 c=1, c=2, c=4096
  same(
    toHex(fishPbkdf2("sha1", utf8("password"), utf8("salt"), 1, 20)),
    "0c60c80f961f0e71f3a9b524af6012062fe037a6",
    "PBKDF2-SHA1 c=1",
  );
  same(
    toHex(fishPbkdf2("sha1", utf8("password"), utf8("salt"), 2, 20)),
    "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957",
    "PBKDF2-SHA1 c=2",
  );
  same(
    toHex(fishPbkdf2("sha1", utf8("password"), utf8("salt"), 4096, 20)),
    "4b007901b765489abead49d926f721d065a429c1",
    "PBKDF2-SHA1 c=4096",
  );

  // PBKDF2-HMAC-SHA256 c=1, c=2, c=4096
  same(
    toHex(fishPbkdf2("sha256", utf8("password"), utf8("salt"), 1, 32)),
    "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
    "PBKDF2-SHA256 c=1",
  );
  same(
    toHex(fishPbkdf2("sha256", utf8("password"), utf8("salt"), 2, 32)),
    "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43",
    "PBKDF2-SHA256 c=2",
  );
  same(
    toHex(fishPbkdf2("sha256", utf8("password"), utf8("salt"), 4096, 32)),
    "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a",
    "PBKDF2-SHA256 c=4096",
  );
});

// ============================================================================
// 4. ChaCha20-Poly1305 (RFC 8439 + Wycheproof edge cases)
// ============================================================================

test("ChaCha20-Poly1305 RFC 8439 vectors and Wycheproof rejections", () => {
  // RFC 8439 section 2.3.2 ChaCha20 block
  const kBlock = fromHex(
    "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
  );
  const nBlock = fromHex("000000090000004a00000000");
  const blk = chacha20Block(kBlock, 1 as u32, nBlock);
  same(
    toHex(blk),
    "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4ed2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e",
    "RFC 8439 ChaCha20 block",
  );

  // RFC 8439 section 2.5.2 Poly1305 MAC
  const pKey = fromHex(
    "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b",
  );
  const pMsg = utf8("Cryptographic Forum Research Group");
  same(
    toHex(poly1305Mac(pKey, pMsg)),
    "a8061dc1305136c6c22b8baf0c0127a9",
    "RFC 8439 Poly1305 MAC",
  );

  // RFC 8439 section 2.8.2 AEAD ChaCha20-Poly1305
  const aeadKey = fromHex(
    "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
  );
  const aeadNonce = fromHex("070000004041424344454647");
  const aeadAad = fromHex("50515253c0c1c2c3c4c5c6c7");
  const aeadPt = utf8(
    "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.",
  );
  const expectedCt =
    "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116";
  const expectedTag = "1ae10b594f09e26a7e902ecbd0600691";

  const sealed = chacha20Poly1305Seal(aeadKey, aeadNonce, aeadPt, aeadAad);
  same(toHex(sealed.ciphertext), expectedCt, "RFC 8439 AEAD ciphertext");
  same(toHex(sealed.tag), expectedTag, "RFC 8439 AEAD tag");

  const opened = chacha20Poly1305Open(
    aeadKey,
    aeadNonce,
    sealed.ciphertext,
    sealed.tag,
    aeadAad,
  );
  assert(opened !== null, "RFC 8439 AEAD open must succeed");
  same(toHex(opened!), toHex(aeadPt), "RFC 8439 AEAD plaintext roundtrip");

  // Wycheproof negative cases
  let badCt = sealed.ciphertext.clone();
  badCt[0] = (badCt[0]! ^ (1 as u8)) as u8;
  assert(
    chacha20Poly1305Open(aeadKey, aeadNonce, badCt, sealed.tag, aeadAad) === null,
    "tampered ciphertext must be rejected",
  );
  let badTag = sealed.tag.clone();
  badTag[15] = (badTag[15]! ^ (1 as u8)) as u8;
  assert(
    chacha20Poly1305Open(aeadKey, aeadNonce, sealed.ciphertext, badTag, aeadAad) === null,
    "tampered tag must be rejected",
  );
  let badAad = aeadAad.clone();
  badAad[0] = (badAad[0]! ^ (1 as u8)) as u8;
  assert(
    chacha20Poly1305Open(aeadKey, aeadNonce, sealed.ciphertext, sealed.tag, badAad) === null,
    "tampered AAD must be rejected",
  );
  assert(
    chacha20Poly1305Open(aeadKey, fromHex("0001020304050607"), sealed.ciphertext, sealed.tag, aeadAad) === null,
    "8-byte invalid nonce must be rejected",
  );
  assert(
    chacha20Poly1305Open(aeadKey, aeadNonce, sealed.ciphertext, sealed.tag.slice(0, 12), aeadAad) === null,
    "truncated 12-byte tag must be rejected",
  );
});

// ============================================================================
// 5. AES-128-GCM and AES-256-GCM (FIPS 197 + NIST SP 800-38D + Wycheproof)
// ============================================================================

test("AES-128/256 block and AES-GCM NIST & Wycheproof vectors", () => {
  // FIPS 197 Appendix C.1 AES-128
  same(
    toHex(
      aesEncryptBlock(
        fromHex("000102030405060708090a0b0c0d0e0f"),
        fromHex("00112233445566778899aabbccddeeff"),
      ),
    ),
    "69c4e0d86a7b0430d8cdb78070b4c55a",
    "FIPS 197 AES-128 block",
  );
  // FIPS 197 Appendix C.3 AES-256
  same(
    toHex(
      aesEncryptBlock(
        fromHex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"),
        fromHex("00112233445566778899aabbccddeeff"),
      ),
    ),
    "8ea2b7ca516745bfeafc49904b496089",
    "FIPS 197 AES-256 block",
  );

  // NIST GCM Test Case 1: AES-128, empty PT, empty AAD
  const empty: u8[] = [];
  const k128Zero = fromHex("00000000000000000000000000000000");
  const ivZero = fromHex("000000000000000000000000");
  const tc1 = aesGcmSeal(k128Zero, ivZero, empty, empty);
  same(toHex(tc1.ciphertext), "", "GCM TC1 empty ct");
  same(toHex(tc1.tag), "58e2fccefa7e3061367f1d57a4e7455a", "GCM TC1 tag");

  // NIST GCM Test Case 4: AES-128, 60-byte PT, 20-byte AAD
  const k4 = fromHex("feffe9928665731c6d6a8f9467308308");
  const iv4 = fromHex("cafebabefacedbaddecaf888");
  const pt4 = fromHex(
    "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
  );
  const aad4 = fromHex("feedfacedeadbeeffeedfacedeadbeefabaddad2");
  const tc4 = aesGcmSeal(k4, iv4, pt4, aad4);
  same(
    toHex(tc4.ciphertext),
    "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091",
    "GCM TC4 ciphertext",
  );
  same(toHex(tc4.tag), "5bc94fbc3221a5db94fae95ae7121a47", "GCM TC4 tag");
  const open4 = aesGcmOpen(k4, iv4, tc4.ciphertext, tc4.tag, aad4);
  assert(open4 !== null, "GCM TC4 open");
  same(toHex(open4!), toHex(pt4), "GCM TC4 plaintext");

  // NIST GCM Test Case 5: AES-128 with non-12-byte (8-byte) IV
  const iv5 = fromHex("cafebabefacedbad");
  const tc5 = aesGcmSeal(k4, iv5, pt4, aad4);
  same(
    toHex(tc5.ciphertext),
    "61353b4c2806934a777ff51fa22a4755699b2a714fcdc6f83766e5f97b6c742373806900e49f24b22b097544d4896b424989b5e1ebac0f07c23f4598",
    "GCM TC5 8-byte IV ciphertext",
  );
  same(toHex(tc5.tag), "3612d2e79e3b0785561be14aaca2fccb", "GCM TC5 8-byte IV tag");

  // NIST GCM Test Case 16: AES-256, 60-byte PT, 20-byte AAD
  const k16 = fromHex(
    "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
  );
  const tc16 = aesGcmSeal(k16, iv4, pt4, aad4);
  same(
    toHex(tc16.ciphertext),
    "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662",
    "GCM TC16 AES-256 ciphertext",
  );
  same(toHex(tc16.tag), "76fc6ece0f4e1768cddf8853bb2d551b", "GCM TC16 AES-256 tag");
  const open16 = aesGcmOpen(k16, iv4, tc16.ciphertext, tc16.tag, aad4);
  assert(open16 !== null, "GCM TC16 open");
  same(toHex(open16!), toHex(pt4), "GCM TC16 plaintext");

  // Wycheproof negative cases
  assert(
    aesGcmOpen(k4, empty, tc4.ciphertext, tc4.tag, aad4) === null,
    "empty IV must be rejected",
  );
  let badTag = tc4.tag.clone();
  badTag[0] = (badTag[0]! ^ (0x80 as u8)) as u8;
  assert(
    aesGcmOpen(k4, iv4, tc4.ciphertext, badTag, aad4) === null,
    "tampered GCM tag must be rejected",
  );
  let badAad = aad4.clone();
  badAad[badAad.length - 1] = (badAad[badAad.length - 1]! ^ (1 as u8)) as u8;
  assert(
    aesGcmOpen(k4, iv4, tc4.ciphertext, tc4.tag, badAad) === null,
    "tampered GCM AAD must be rejected",
  );
});

// ============================================================================
// 6. X25519 (RFC 7748 + Wycheproof low-order points)
// ============================================================================

test("X25519 RFC 7748 vectors and Wycheproof low-order point rejection", () => {
  // RFC 7748 section 5.2 Test Vector 1
  const s1 = fromHex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4");
  const u1 = fromHex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c");
  same(
    toHex(x25519(s1, u1)),
    "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552",
    "RFC 7748 vector 1",
  );

  // RFC 7748 section 6.1 Diffie-Hellman
  const alicePriv = fromHex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a");
  const bobPriv = fromHex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb");
  const alicePub = x25519PublicKey(alicePriv);
  const bobPub = x25519PublicKey(bobPriv);
  same(
    toHex(alicePub),
    "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
    "Alice public key",
  );
  same(
    toHex(bobPub),
    "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f",
    "Bob public key",
  );
  const sharedA = x25519SharedSecret(alicePriv, bobPub);
  const sharedB = x25519SharedSecret(bobPriv, alicePub);
  assert(sharedA !== null && sharedB !== null, "X25519 shared secret non-null");
  same(
    toHex(sharedA!),
    "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742",
    "RFC 7748 shared secret A",
  );
  same(toHex(sharedB!), toHex(sharedA!), "RFC 7748 shared secret symmetry");

  // Wycheproof low-order points must be rejected (all-zero output -> null)
  const lowOrderPoints: string[] = [
    "0000000000000000000000000000000000000000000000000000000000000000",
    "0100000000000000000000000000000000000000000000000000000000000000",
    "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
    "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
    "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
    "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
    "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
  ];
  for (let i: usize = 0; i < lowOrderPoints.length; i++) {
    assert(
      x25519SharedSecret(alicePriv, fromHex(lowOrderPoints[i]!)) === null,
      "Wycheproof low-order point must be rejected: " + String(i),
    );
  }
});

// ============================================================================
// 7. Ed25519 (RFC 8032 + Wycheproof edge cases)
// ============================================================================

test("Ed25519 RFC 8032 vectors and Wycheproof edge cases", () => {
  // RFC 8032 section 7.1 TEST 1 (empty message)
  const seed1 = fromHex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60");
  const pub1 = ed25519PublicKey(seed1);
  same(
    toHex(pub1),
    "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
    "RFC 8032 TEST 1 pubkey",
  );
  const empty: u8[] = [];
  const sig1 = ed25519Sign(seed1, empty);
  same(
    toHex(sig1),
    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
    "RFC 8032 TEST 1 signature",
  );
  assert(ed25519Verify(pub1, empty, sig1), "RFC 8032 TEST 1 verify");

  // RFC 8032 section 7.1 TEST 2 (1-byte message 0x72)
  const seed2 = fromHex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb");
  const msg2 = fromHex("72");
  const pub2 = ed25519PublicKey(seed2);
  same(
    toHex(pub2),
    "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
    "RFC 8032 TEST 2 pubkey",
  );
  const sig2 = ed25519Sign(seed2, msg2);
  same(
    toHex(sig2),
    "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
    "RFC 8032 TEST 2 signature",
  );
  assert(ed25519Verify(pub2, msg2, sig2), "RFC 8032 TEST 2 verify");

  // Wycheproof negative: modified message
  assert(!ed25519Verify(pub2, fromHex("73"), sig2), "wrong message rejected");

  // Wycheproof negative: non-canonical S >= L (add L to valid S in sig1)
  const edL = fromHex(
    "edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010",
  );
  let malleableSig = sig1.clone();
  let carry: u16 = 0;
  for (let i: usize = 0; i < 32; i++) {
    const sum = (malleableSig[32 + i]! as u16) + (edL[i]! as u16) + carry;
    malleableSig[32 + i] = (sum & (0xff as u16)) as u8;
    carry = sum >> (8 as u16);
  }
  assert(
    !ed25519Verify(pub1, empty, malleableSig),
    "Wycheproof non-canonical S >= L must be rejected",
  );

  // Wycheproof negative: small-order public keys (order 1, 2, 8)
  const smallOrderKeys: string[] = [
    "0100000000000000000000000000000000000000000000000000000000000000",
    "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
    "c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a",
  ];
  for (let i: usize = 0; i < smallOrderKeys.length; i++) {
    const smallPk = fromHex(smallOrderKeys[i]!);
    // Forge R = identity, S = 0 which would satisfy [8][S]B == [8]R + [8][k]A if small-order keys aren't rejected.
    let forgedSig: u8[] = new Array(64).fill(0 as u8);
    forgedSig[0] = 1 as u8;
    assert(
      !ed25519Verify(smallPk, empty, forgedSig),
      "Wycheproof small-order public key must be rejected: " + String(i),
    );
  }

  // Wycheproof negative: non-canonical y >= p in public key
  const nonCanonicalPk = fromHex(
    "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
  );
  assert(
    !ed25519Verify(nonCanonicalPk, empty, sig1),
    "non-canonical y >= p must be rejected",
  );
});

// ============================================================================
// 8. NIST P-256 / ECDSA-P256 (RFC 6979 + ECDH + Wycheproof edge cases)
// ============================================================================

test("P-256 keygen, ECDH, RFC 6979 ECDSA, and Wycheproof edge cases", () => {
  // Generator check: [1]G
  const onePriv = fromHex(
    "0000000000000000000000000000000000000000000000000000000000000001",
  );
  const gPub = p256PublicKey(onePriv);
  assert(gPub !== null, "p256PublicKey(1) must succeed");
  same(
    toHex(gPub!),
    "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5",
    "P-256 generator G",
  );

  // RFC 6979 Appendix A.2.5 (P-256, SHA-256)
  const rfcPriv = fromHex(
    "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721",
  );
  const rfcPub = p256PublicKey(rfcPriv);
  assert(rfcPub !== null, "RFC 6979 public key");
  same(
    toHex(rfcPub!),
    "0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299",
    "RFC 6979 P-256 public key",
  );

  const sigSample = p256Sign(rfcPriv, utf8("sample"));
  assert(sigSample !== null, "RFC 6979 sign 'sample'");
  same(
    toHex(sigSample!),
    "efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8",
    "RFC 6979 P-256 SHA-256 'sample' (r || s)",
  );
  assert(p256Verify(rfcPub!, utf8("sample"), sigSample!), "verify raw r||s");

  // Verify compressed public key decoding as well
  let compressedPub: u8[] = new Array(33).fill(0 as u8);
  compressedPub[0] = (rfcPub![64]! & (1 as u8)) === (1 as u8) ? (0x03 as u8) : (0x02 as u8);
  for (let i: usize = 0; i < 32; i++) compressedPub[1 + i] = rfcPub![1 + i]!;
  assert(
    p256Verify(compressedPub, utf8("sample"), sigSample!),
    "verify with compressed P-256 public key",
  );

  // Verify strict DER signature encoding for the same (r, s)
  const derSample = fromHex(
    "3046022100efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716022100f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8",
  );
  assert(p256Verify(rfcPub!, utf8("sample"), derSample), "verify strict DER");

  // ECDH symmetry (uncompressed and compressed)
  const bobPriv = fromHex(
    "0000000000000000000000000000000000000000000000000000000000000007",
  );
  const bobPub = p256PublicKey(bobPriv)!;
  const ecdh1 = p256Ecdh(rfcPriv, bobPub);
  const ecdh2 = p256Ecdh(bobPriv, compressedPub);
  assert(ecdh1 !== null && ecdh2 !== null, "P-256 ECDH succeeds");
  same(toHex(ecdh1!), toHex(ecdh2!), "P-256 ECDH symmetry");

  // Wycheproof negative cases
  const zero32 = new Array(32).fill(0 as u8);
  const nBytes = fromHex(
    "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551",
  );
  assert(p256PublicKey(zero32) === null, "d=0 rejected");
  assert(p256PublicKey(nBytes) === null, "d=n rejected");

  // Off-curve point (flip bit in y)
  let offCurve = rfcPub!.clone();
  offCurve[64] = (offCurve[64]! ^ (1 as u8)) as u8;
  assert(p256Ecdh(bobPriv, offCurve) === null, "off-curve ECDH rejected");
  assert(!p256Verify(offCurve, utf8("sample"), sigSample!), "off-curve verify rejected");

  // r=0, s=0, r=n, s=n
  const digest = fishSha256(utf8("sample"));
  assert(!p256VerifyDigest(rfcPub!, digest, zero32, sigSample!.slice(32, 64)), "r=0 rejected");
  assert(!p256VerifyDigest(rfcPub!, digest, sigSample!.slice(0, 32), zero32), "s=0 rejected");
  assert(!p256VerifyDigest(rfcPub!, digest, nBytes, sigSample!.slice(32, 64)), "r=n rejected");
  assert(!p256VerifyDigest(rfcPub!, digest, sigSample!.slice(0, 32), nBytes), "s=n rejected");

  // Malformed DER: trailing garbage byte
  let derTrail = derSample.clone();
  derTrail.push(0x00 as u8);
  assert(!p256Verify(rfcPub!, utf8("sample"), derTrail), "DER trailing byte rejected");

  // Valid 64-byte DER signature (lenR + lenS == 58) must not be misclassified as raw-only
  const pub64 = fromHex(
    "048b82c44acc0cdefc3703a5bfc52a8b8644c3c2b5f33d9f05f8c499906e0bd7b8689a36387563865be213006b9455fb0413420002b081ab35bd946fa939142be0",
  );
  const der64 = fromHex(
    "303e02206b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296021a0102030405060708090a0b0c0d0e0f101112131415161718191a",
  );
  assert(der64.length === 64, "64-byte DER signature length");
  assert(
    p256Verify(pub64, utf8("der64"), der64),
    "valid 64-byte DER signature must verify",
  );
});

// ============================================================================
// 9. RSA PKCS#1 v1.5 and RSA-PSS Verification (RFC 8017 + Wycheproof)
// ============================================================================

test("RSA PKCS#1 v1.5 and RSA-PSS verification and Wycheproof edge cases", () => {
  const n = fromHex(
    "c1fa94e6a716b5135af2a8796d413e3773ec6aa27338e42dda18e3516eae4d94c1f1b0556c8ae37277756c90cda682ed619a8503b9b83ca6df66c1282697ec774cbe724dfbf650d125e33707966e05c42567025f3cc5509b3348fca068c79d7c03d9474b97b61a6df1b2d2cbc149bc737df9131bac5ff3e100396e3604fe08ff",
  );
  const e = fromHex("010001");
  const msg = utf8("Fish Lang RSA verification test vector");

  // Small bigModPow sanity check: 5^3 mod 13 = 125 mod 13 = 8
  same(
    toHex(bigModPow(fromHex("05"), fromHex("03"), fromHex("0d"))),
    "08",
    "bigModPow sanity",
  );

  // Valid PKCS#1 v1.5 SHA-256
  const sigPkcs1Valid = fromHex(
    "b96d2823696f346e753be3873959d610e23fe7568565611e8bea49f9d6fd289e252ee4e98135098770a186bde860dfc9a0e6513fe989503fcc77f6306e71cbcc58975bddb4eff8c3987afad3c80c4426100afd5e1c73111afc3235a5abf61167962832b8db9b9c70f05a11d08d4705e1d23cb0889677039161a75f23295abbe7",
  );
  assert(
    rsaVerifyPkcs1v15(n, e, "sha256", msg, sigPkcs1Valid),
    "valid RSA PKCS#1 v1.5 SHA-256 must verify",
  );
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha256", utf8("tampered message"), sigPkcs1Valid),
    "wrong message must be rejected",
  );
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha512", msg, sigPkcs1Valid),
    "wrong hash algorithm must be rejected",
  );

  // Wycheproof PKCS#1 v1.5 edge cases:
  // 1. Missing ASN.1 NULL parameter in DigestInfo
  const sigNoNull = fromHex(
    "0a1e8125b0070910542073c98784a735048963d6601955dd48d805b455f54313652c15c0fa330f0e1512d729c15e33a733e8b750ec943e5d7c502a367fc857064b84b2212828a5610b802d3b43684d0a070d63d3f537c68d538ce176198dc143de8276d4fa67866817d4a549cce68fb27f61fe67fe54fe7490a2848e43d78c53",
  );
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha256", msg, sigNoNull),
    "Wycheproof missing NULL in DigestInfo must be rejected",
  );

  // 2. Trailing garbage byte after DigestInfo
  const sigTrail = fromHex(
    "6871d361b332b9945b3c578806b5d4d59d436e6787acdf93c259cfc6e8c688a0e6dedbce8379688d3a0288c743519180050b3fa1f8a1034c63837d8279d065675e086a77632747cbbeb7cc4c1d72e72796728d09d8fbf8aff7cc643109f176eabdc3f61d808920afd7f64b640d9dffc6ee674bdd150af9ab09962e517add6fa2",
  );
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha256", msg, sigTrail),
    "Wycheproof trailing garbage after DigestInfo must be rejected",
  );

  // 3. Wrong block type 0x02 instead of 0x01
  const sigBt2 = fromHex(
    "235c9a99de6acbc8b5f6fc12df8f4f4f3e70e1bfa209839b8c86eeff7f4e6411aac2dfaf5b5f040d31c131a42df5389e007743088341c30dbfaa5202676ddb3a3b96d11647c0c5c3d39793cf7b6a4e67e785d57509f59b8390e254a87c5cc59c9cf29b716e0ed310778f82290cdf05c3d96f69ab5aadeda8a0fdff2e05c57e2c",
  );
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha256", msg, sigBt2),
    "Wycheproof wrong block type 0x02 must be rejected",
  );

  // 4. Non-0xff byte inside PS padding
  const sigBadPs = fromHex(
    "a2c40dcea317fd1be4a590a0c27f1df7349274b4662125ccb85a572d7643ba99750b43e5f5e18675fd1fd34247f24bb992ff1b1e95cb7b48d316d5d7e1a1d660f99b42c7d6b6f0a2afb37571a6b276a44ddeb837f03a028f00ff002a44d2285cb2310875750b0394d16f8176fabf987b8f8fdecc3d7d32c1feb8bc41a3dbe3b7",
  );
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha256", msg, sigBadPs),
    "Wycheproof non-0xff byte in PS must be rejected",
  );

  // 5. Signature integer >= n rejected
  assert(
    !rsaVerifyPkcs1v15(n, e, "sha256", msg, n),
    "signature >= n must be rejected",
  );

  // 6. Key parameter validation: e >= n, even n, e = 2, oversized modulus (> 16384 bits)
  assert(
    !rsaVerifyPkcs1v15(n, n, "sha256", msg, sigPkcs1Valid),
    "exponent e == n must be rejected",
  );
  let eTooBig = n.clone();
  eTooBig.unshift(0x01 as u8);
  assert(
    !rsaVerifyPkcs1v15(n, eTooBig, "sha256", msg, sigPkcs1Valid),
    "exponent e > n must be rejected",
  );
  let evenN = n.clone();
  evenN[evenN.length - 1] = (evenN[evenN.length - 1]! & (0xfe as u8)) as u8;
  assert(
    !rsaVerifyPkcs1v15(evenN, e, "sha256", msg, sigPkcs1Valid),
    "even modulus n must be rejected",
  );
  assert(
    !rsaVerifyPkcs1v15(n, fromHex("02"), "sha256", msg, sigPkcs1Valid),
    "exponent e == 2 must be rejected",
  );
  let hugeN: u8[] = new Array(2049).fill(0xff as u8);
  let hugeSig: u8[] = new Array(2049).fill(0x01 as u8);
  assert(
    !rsaVerifyPkcs1v15(hugeN, e, "sha256", msg, hugeSig),
    "oversized modulus > 2048 bytes must be rejected",
  );

  // Valid RSA-PSS SHA-256 (saltLen = 32)
  const sigPssValid = fromHex(
    "750ca9918a979b3aa34720db5e8f19b479b8b1deb6a8f8de1df948015c228466fd3283488d75f641d011bbee6585c80ec605347da5a4f69d61a15167b9ba16994796166f4d4bf3be84529f98e783b042dfe3ab5e713008d7e10937b05a367c211ab192e8422078a09273d8491e45dd74d42cae29df6232766064ac96a72669c5",
  );
  assert(
    rsaVerifyPss(n, e, "sha256", msg, sigPssValid, 32),
    "valid RSA-PSS SHA-256 (saltLen=32) must verify",
  );
  assert(
    rsaVerifyPss(n, e, "sha256", msg, sigPssValid, -1),
    "valid RSA-PSS SHA-256 (auto saltLen) must verify",
  );
  assert(
    !rsaVerifyPss(n, e, "sha256", msg, sigPssValid, 20),
    "RSA-PSS mismatched explicit saltLen must be rejected",
  );

  // Wycheproof RSA-PSS bad trailer (0xbd instead of 0xbc)
  const sigPssBadTrailer = fromHex(
    "108b09e07d0b91fd9b08f41dcfafd4c7b8ec01de6b973299f7c36fbe21d11767c09c75158b414dec83936cbe1f2ae2dc9fef8a30e60a4bda3768b129d2d7c9e66dc03affbe280b6227ec2fe5c1008b0f0c5bfc595a93b965f7bec3def6d62653fd5e1e497c23e0403b1e1cb4047c2bfc40b3cc8daa6b51899e9e1c4e71cab34a",
  );
  assert(
    !rsaVerifyPss(n, e, "sha256", msg, sigPssBadTrailer, 32),
    "Wycheproof RSA-PSS bad trailer 0xbd must be rejected",
  );
});
