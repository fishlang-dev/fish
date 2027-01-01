// Pure-Fish constant-time cryptographic primitives facade.
// Re-exports hashes, HMAC, HKDF, PBKDF2, ChaCha20-Poly1305, AES-GCM,
// X25519, Ed25519, P-256 ECDH/ECDSA, and RSA PKCS#1 v1.5 / RSA-PSS verification.

export {
  ctEqBytes,
  ctIsZeroU64,
  ctSelectU32,
  ctSelectU64,
  ctSelectU8,
  ctZeroize,
  fishHash,
  fishHashBlockSize,
  fishHashDigestSize,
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
  Sha1State,
  Sha256State,
  Sha512State,
  type FishHashAlg,
} from "./crypto/hash.fsh";

export {
  aesEncryptBlock,
  aesGcmOpen,
  aesGcmSeal,
  chacha20Block,
  chacha20Poly1305Open,
  chacha20Poly1305Seal,
  chacha20Xor,
  poly1305Mac,
  type AeadSealed,
} from "./crypto/aead.fsh";

export {
  ed25519PublicKey,
  ed25519Sign,
  ed25519Verify,
  x25519,
  x25519PublicKey,
  x25519SharedSecret,
} from "./crypto/curve25519.fsh";

export {
  p256Ecdh,
  p256PublicKey,
  p256Sign,
  p256SignDigest,
  p256Verify,
  p256VerifyDigest,
} from "./crypto/p256.fsh";

export {
  bigModPow,
  rsaVerifyPkcs1v15,
  rsaVerifyPss,
} from "./crypto/rsa.fsh";
