// case: webauthn_passkeys
// expect: ed25519 -8 0
// expect: 43 2 none dTE
// expect: CQgHBg -7 0 true
// expect: origin the response comes from 'https://example.com', not 'https://evil.com'
// expect: count 7
// expect: counter the passkey's sign count went from 7 to 7, which a cloned authenticator shows
// A fake authenticator registers ES256 and Ed25519 passkeys with 'none' attestation and logs in
// with them; a response from another origin, and a replayed login whose sign count didn't rise,
// are refused.
import { registrationOptions, authenticationOptions, verifyRegistration, verifyAuthentication, WebAuthnError } from "std:webauthn";
import { generateKeyPairSync, sha256, sign, type KeyObject } from "std:crypto";

// A fake authenticator: CBOR written by hand for the few shapes WebAuthn sends.
function b64(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}
function cborBytes(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  const n = bytes.length as i64;
  if (n < 24) out.push((64 + n) as u8);
  else if (n < 256) {
    out.push(88 as u8);
    out.push(n as u8);
  } else {
    out.push(89 as u8);
    out.push((n >> 8) as u8);
    out.push((n & 255) as u8);
  }
  for (const b of bytes) out.push(b);
  return out;
}
function text(s: string): u8[] {
  const b = new TextEncoder().encode(s);
  let out: u8[] = [(96 + b.length) as u8];
  for (const x of b) out.push(x);
  return out;
}
function authData(rpId: string, flags: i64, count: i64, credential: Ref<u8[]>): u8[] {
  let out = sha256(rpId);
  out.push(flags as u8);
  for (const shift of [24, 16, 8, 0]) out.push(((count >> shift) & 255) as u8);
  for (const b of credential) out.push(b);
  return out;
}
function client(type: string, challenge: string, origin: string): string {
  return b64(new TextEncoder().encode(JSON.stringify({ type: type, challenge: challenge, origin: origin })));
}
function main(): void throws WebAuthnError | TypeError {
  ed25519();
  const pair = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const jwk = pair.publicKey.export({ format: "jwk" });
  const x = u8.fromBase64(jwk.x, { alphabet: "base64url" });
  const y = u8.fromBase64(jwk.y!, { alphabet: "base64url" });
  const opts = registrationOptions({ rpId: "example.com", rpName: "Example", userId: "u1", userName: "ann" });
  console.log(opts.challenge.length, opts.pubKeyCredParams.length, opts.attestation, opts.user.id);
  const credId: u8[] = [9, 8, 7, 6];
  let cred: u8[] = new Array(16).fill(0 as u8);
  cred.push(0 as u8);
  cred.push(4 as u8);
  for (const b of credId) cred.push(b);
  for (const b of [165, 1, 2, 3, 38, 32, 1, 33]) cred.push(b as u8);
  for (const b of cborBytes(x)) cred.push(b);
  cred.push(34 as u8);
  for (const b of cborBytes(y)) cred.push(b);
  let att: u8[] = [163 as u8];
  for (const b of text("fmt")) att.push(b);
  for (const b of text("none")) att.push(b);
  for (const b of text("attStmt")) att.push(b);
  att.push(160 as u8);
  for (const b of text("authData")) att.push(b);
  for (const b of cborBytes(authData("example.com", 69, 0, cred))) att.push(b);
  const reg = { id: b64(credId), rawId: b64(credId), type: "public-key", response: { clientDataJSON: client("webauthn.create", opts.challenge, "https://example.com"), attestationObject: b64(att) } };
  let passkey = verifyRegistration({ response: reg.clone(), expectedChallenge: opts.challenge.clone(), expectedOrigin: "https://example.com", expectedRpId: "example.com" });
  console.log(passkey.id, passkey.algorithm, passkey.signCount, passkey.publicKey.startsWith("-----BEGIN PUBLIC KEY-----"));
  try {
    verifyRegistration({ response: reg, expectedChallenge: opts.challenge, expectedOrigin: "https://evil.com", expectedRpId: "example.com" });
  } catch (e) {
    console.log(e.code, e.message);
  }
  const login = authenticationOptions({ rpId: "example.com", allowCredentials: [passkey.id.clone()] });
  const data = authData("example.com", 5, 7, []);
  const cd = client("webauthn.get", login.challenge, "https://example.com");
  let signed = data.clone();
  for (const b of sha256(u8.fromBase64(cd, { alphabet: "base64url" }))) signed.push(b);
  const sig = sign("sha256", signed, pair.privateKey);
  const res = { id: passkey.id.clone(), rawId: passkey.id.clone(), type: "public-key", response: { clientDataJSON: cd.clone(), authenticatorData: b64(data), signature: b64(sig) } };
  const count = verifyAuthentication({ response: res.clone(), expectedChallenge: login.challenge.clone(), expectedOrigin: "https://example.com", expectedRpId: "example.com", passkey: passkey.clone() });
  console.log("count", count);
  passkey.signCount = count;
  try {
    verifyAuthentication({ response: res, expectedChallenge: login.challenge, expectedOrigin: "https://example.com", expectedRpId: "example.com", passkey: passkey.clone() });
  } catch (e) {
    console.log(e.code, e.message);
  }
}
// An Ed25519 passkey, registered and used to log in once.
function ed25519(): void throws WebAuthnError | TypeError {
  const pair = generateKeyPairSync("ed25519");
  const x = u8.fromBase64(pair.publicKey.export({ format: "jwk" }).x, { alphabet: "base64url" });
  const opts = registrationOptions({ rpId: "example.com", rpName: "Example", userId: "u2", userName: "bo" });
  const credId: u8[] = [1, 2];
  let cred: u8[] = new Array(16).fill(0 as u8);
  cred.push(0 as u8);
  cred.push(2 as u8);
  for (const b of credId) cred.push(b);
  for (const b of [164, 1, 1, 3, 39, 32, 6, 33]) cred.push(b as u8);
  for (const b of cborBytes(x)) cred.push(b);
  let att: u8[] = [163 as u8];
  for (const b of text("fmt")) att.push(b);
  for (const b of text("none")) att.push(b);
  for (const b of text("attStmt")) att.push(b);
  att.push(160 as u8);
  for (const b of text("authData")) att.push(b);
  for (const b of cborBytes(authData("example.com", 69, 0, cred))) att.push(b);
  const reg = { id: b64(credId), rawId: b64(credId), type: "public-key", response: { clientDataJSON: client("webauthn.create", opts.challenge, "https://example.com"), attestationObject: b64(att) } };
  const passkey = verifyRegistration({ response: reg, expectedChallenge: opts.challenge.clone(), expectedOrigin: "https://example.com", expectedRpId: "example.com" });
  const login = authenticationOptions({ rpId: "example.com" });
  const data = authData("example.com", 5, 0, []);
  const cd = client("webauthn.get", login.challenge, "https://example.com");
  let signed = data.clone();
  for (const b of sha256(u8.fromBase64(cd, { alphabet: "base64url" }))) signed.push(b);
  const sig = sign(null, signed, pair.privateKey);
  const res = { id: passkey.id.clone(), rawId: passkey.id.clone(), type: "public-key", response: { clientDataJSON: cd, authenticatorData: b64(data), signature: b64(sig) } };
  const count = verifyAuthentication({ response: res, expectedChallenge: login.challenge.clone(), expectedOrigin: "https://example.com", expectedRpId: "example.com", passkey: passkey.clone() });
  console.log("ed25519", passkey.algorithm, count);
}
