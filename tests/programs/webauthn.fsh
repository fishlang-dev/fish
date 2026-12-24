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
// case: webauthn_refusals
// expect: as sent: accepted; accepted
// expect: type: type the response is for 'webauthn.other', not 'webauthn.create'; type the response is for 'webauthn.other', not 'webauthn.get'
// expect: challenge: challenge the response's challenge isn't the one sent; challenge the response's challenge isn't the one sent
// expect: origin: origin the response comes from 'https://evil.com', not 'https://example.com'; origin the response comes from 'https://evil.com', not 'https://example.com'
// expect: cross-origin: origin the response was made in a cross-origin frame; origin the response was made in a cross-origin frame
// expect: rpId: rpId the authenticator data is for another rpId than 'example.com'; rpId the authenticator data is for another rpId than 'example.com'
// expect: rpId's hash wrong in its last byte: rpId the authenticator data is for another rpId than 'example.com'; rpId the authenticator data is for another rpId than 'example.com'
// expect: not present: user the authenticator didn't see the user present; user the authenticator didn't see the user present
// expect: not verified: accepted; accepted
// expect: not verified, required: user the authenticator didn't verify the user; user the authenticator didn't verify the user
// expect: another id: malformed the response's id isn't the credential's; malformed the response is for another passkey than the one given
// expect: another key's signature: signature the response's signature doesn't match the passkey
// expect: a changed signature: signature the response's signature doesn't match the passkey
// expect: signed over other data: signature the response's signature doesn't match the passkey
// expect: signed over other client data: signature the response's signature doesn't match the passkey
// expect: no signature: signature the response's signature doesn't match the passkey
// expect: count 5 then 6: accepted
// expect: count 5 then 5: counter the passkey's sign count went from 5 to 5, which a cloned authenticator shows
// expect: count 5 then 4: counter the passkey's sign count went from 5 to 4, which a cloned authenticator shows
// expect: count 5 then 0: counter the passkey's sign count went from 5 to 0, which a cloned authenticator shows
// Each check a passkey's registration and login make, met by a response wrong in that one thing
// and right, signature included, in every other.
import { verifyRegistration, verifyAuthentication, type Passkey, WebAuthnError } from "std:webauthn";
import { generateKeyPairSync, sha256, sign, type KeyObject } from "std:crypto";

// What a fake authenticator and browser answer with.
type Answer = {
  type: string | null;
  challenge: string;
  origin: string;
  crossOrigin: boolean;
  rpId: string;
  slip: i64;
  flags: i64;
  count: i64;
  id: string;
  required: boolean;
};
function right(): Answer {
  return { type: null, challenge: "c2VudA", origin: "https://example.com", crossOrigin: false, rpId: "example.com", slip: 0, flags: 5, count: 0, id: "AQI", required: false };
}
function b64(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}
function client(a: Ref<Answer>, type: string): string {
  return JSON.stringify({ type: a.type ?? type, challenge: a.challenge, origin: a.origin, crossOrigin: a.crossOrigin });
}
function authData(a: Ref<Answer>, more: i64): u8[] {
  let out = sha256(a.rpId);
  out[31] = out[31] ^ (a.slip as u8);
  out.push((a.flags + more) as u8);
  for (const shift of [24, 16, 8, 0]) out.push(((a.count >> shift) & 255) as u8);
  return out;
}
function register(a: Ref<Answer>, key: Ref<KeyObject>): string {
  let auth = authData(a, 64);
  for (let i = 0; i < 17; i++) auth.push(0);
  for (const b of [2, 1, 2, 164, 1, 1, 3, 39, 32, 6, 33, 88, 32]) auth.push(b as u8);
  try {
    for (const b of u8.fromBase64(key.export({ format: "jwk" }).x, { alphabet: "base64url" })) auth.push(b);
    let att: u8[] = [162];
    for (const b of new TextEncoder().encode("cfmtdnonehauthData")) att.push(b);
    att.push(88);
    att.push(auth.length as u8);
    for (const b of auth) att.push(b);
    verifyRegistration({
      response: { id: a.id, rawId: a.id, type: "public-key", response: { clientDataJSON: b64(new TextEncoder().encode(client(a, "webauthn.create"))), attestationObject: b64(att) } },
      expectedChallenge: "c2VudA", expectedOrigin: "https://example.com", expectedRpId: "example.com", requireUserVerification: a.required,
    });
    return "accepted";
  } catch (e) {
    return e instanceof WebAuthnError ? e.code + " " + e.message : "an error";
  }
}
function signed(auth: Ref<u8[]>, sent: string, key: Ref<KeyObject>): u8[] {
  let data = auth.clone();
  for (const b of sha256(sent)) data.push(b);
  return sign(null, data, key);
}
function login(a: Ref<Answer>, signature: u8[], passkey: Ref<Passkey>): string {
  try {
    verifyAuthentication({
      response: { id: a.id, rawId: a.id, type: "public-key", response: { clientDataJSON: b64(new TextEncoder().encode(client(a, "webauthn.get"))), authenticatorData: b64(authData(a, 0)), signature: b64(signature) } },
      expectedChallenge: "c2VudA", expectedOrigin: "https://example.com", expectedRpId: "example.com", passkey: passkey.clone(), requireUserVerification: a.required,
    });
    return "accepted";
  } catch (e) {
    return e.code + " " + e.message;
  }
}
function main(): void {
  const pair = generateKeyPairSync("ed25519");
  const other = generateKeyPairSync("ed25519");
  let passkey: Passkey = { id: "AQI", publicKey: pair.publicKey.export({ format: "pem" }), algorithm: -8, signCount: 0 };
  const sign1 = (a: Ref<Answer>): u8[] => signed(authData(a, 0), client(a, "webauthn.get"), pair.privateKey);
  console.log("as sent: " + register(right(), pair.publicKey) + "; " + login(right(), sign1(right()), passkey));
  let wrong: [string, Answer][] = [];
  wrong.push(["type", { ...right(), type: "webauthn.other" }]);
  wrong.push(["challenge", { ...right(), challenge: "b3RoZXI" }]);
  wrong.push(["origin", { ...right(), origin: "https://evil.com" }]);
  wrong.push(["cross-origin", { ...right(), crossOrigin: true }]);
  wrong.push(["rpId", { ...right(), rpId: "evil.com" }]);
  wrong.push(["rpId's hash wrong in its last byte", { ...right(), slip: 1 }]);
  wrong.push(["not present", { ...right(), flags: 4 }]);
  wrong.push(["not verified", { ...right(), flags: 1 }]);
  wrong.push(["not verified, required", { ...right(), flags: 1, required: true }]);
  wrong.push(["another id", { ...right(), id: "AQM" }]);
  for (const [what, a] of wrong) console.log(what + ": " + register(a, pair.publicKey) + "; " + login(a, sign1(a), passkey));

  const a = right();
  console.log("another key's signature: " + login(a, signed(authData(a, 0), client(a, "webauthn.get"), other.privateKey), passkey));
  let changed = sign1(a);
  changed[5] = changed[5] ^ 1;
  console.log("a changed signature: " + login(a, changed, passkey));
  console.log("signed over other data: " + login(a, signed(authData({ ...right(), count: 9 }, 0), client(a, "webauthn.get"), pair.privateKey), passkey));
  console.log("signed over other client data: " + login(a, signed(authData(a, 0), client({ ...right(), challenge: "b3RoZXI" }, "webauthn.get"), pair.privateKey), passkey));
  console.log("no signature: " + login(a, [], passkey));
  passkey.signCount = 5;
  for (const count of [6, 5, 4, 0]) {
    const next: Answer = { ...right(), count };
    console.log("count 5 then " + String(count) + ": " + login(next, sign1(next), passkey));
  }
}

// case: webauthn_malformed
// expect: whole: accepted
// expect: attestation cut short: 0 accepted, 0 not malformed
// expect: authenticator data cut short: 0 accepted, 0 not malformed
// expect: empty: malformed the attestationObject isn't well-formed CBOR
// expect: not a map: malformed the attestationObject isn't a CBOR map
// expect: no format: malformed the attestation isn't of format 'none', the only one taken; ask for attestation 'none'
// expect: another format: malformed the attestation isn't of format 'none', the only one taken; ask for attestation 'none'
// expect: no authData: malformed the attestationObject has no authData
// expect: authData as text: malformed the attestationObject has no authData
// expect: nested too deep: malformed the attestationObject isn't well-formed CBOR
// expect: more entries than bytes: malformed the attestationObject isn't well-formed CBOR
// expect: a string past the end: malformed the attestationObject's CBOR runs past its end
// expect: a length of 2^63: malformed the attestationObject uses CBOR WebAuthn doesn't
// expect: a length of 2^63 - 1: malformed the attestationObject's CBOR runs past its end
// expect: a length cut short: malformed the attestationObject uses CBOR WebAuthn doesn't
// expect: an indefinite length: malformed the attestationObject uses CBOR WebAuthn doesn't
// expect: a tag: malformed the attestationObject uses CBOR WebAuthn doesn't
// expect: a float: malformed the attestationObject uses CBOR WebAuthn doesn't
// expect: no credential flag: malformed the authenticator data holds no credential
// expect: a credential ID past the end: malformed the authenticator data's credential ID runs past its end
// expect: a key with no algorithm: malformed the COSE key has no integer under 3
// expect: a key with no x: malformed the COSE key has no bytes under -2
// expect: a key that is no map: malformed the COSE key has no integer under 1
// expect: a key of another algorithm: algorithm the passkey's key isn't ES256 on P-256 or EdDSA on Ed25519
// expect: a key of another curve: algorithm the passkey's key isn't ES256 on P-256 or EdDSA on Ed25519
// expect: a key of another type: algorithm the passkey's key isn't ES256 on P-256 or EdDSA on Ed25519
// expect: a P-256 key: accepted
// expect: a P-256 key of another type: algorithm the passkey's key isn't ES256 on P-256 or EdDSA on Ed25519
// expect: a P-256 key of another curve: algorithm the passkey's key isn't ES256 on P-256 or EdDSA on Ed25519
// expect: a point off the curve: algorithm
// expect: not base64url: malformed the attestationObject isn't base64url
// expect: client data not base64url: malformed the clientDataJSON isn't base64url
// expect: client data not JSON: malformed
// expect: login data too short: malformed the authenticator data is under 37 bytes
// expect: login signature not base64url: malformed the signature isn't base64url
// expect: a stored key that is none: algorithm
// Truncated and malformed CBOR, authenticator data and client data are each refused with an error,
// never a panic, and never taken.
import { verifyRegistration, verifyAuthentication } from "std:webauthn";
import { generateKeyPairSync, sha256 } from "std:crypto";

function b64(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}
// Bytes written as numbers and text, text standing for its ASCII codes.
function bytes(...parts: (i64 | string)[]): u8[] {
  let out: u8[] = [];
  for (const p of parts) {
    if (typeof p === "string") for (const b of new TextEncoder().encode(p)) out.push(b);
    else out.push(p as u8);
  }
  return out;
}
function joined(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out = a.clone();
  for (const x of b) out.push(x);
  return out;
}
function wrapped(auth: Ref<u8[]>): u8[] {
  return joined(bytes(162, "cfmt", "dnone", "hauthData", 88, auth.length as i64), auth);
}
// Authenticator data for the credential 1, 2 with the given flags and COSE key.
function authData(flags: i64, key: Ref<u8[]>): u8[] {
  let out = sha256("example.com");
  out.push(flags as u8);
  for (let i = 0; i < 21; i++) out.push(0);
  return joined(joined(out, bytes(2, 1, 2)), key);
}
const CLIENT = b64(new TextEncoder().encode(JSON.stringify({ type: "webauthn.create", challenge: "c", origin: "https://example.com" })));
function register(attestation: string, client: string): string {
  try {
    verifyRegistration({
      response: { id: "AQI", rawId: "AQI", type: "public-key", response: { clientDataJSON: client, attestationObject: attestation } },
      expectedChallenge: "c", expectedOrigin: "https://example.com", expectedRpId: "example.com",
    });
    return "accepted";
  } catch (e) {
    return e.code + " " + e.message;
  }
}
function given(attestation: Ref<u8[]>): string {
  return register(b64(attestation), CLIENT);
}
function login(auth: string, signature: string, publicKey: string): string {
  try {
    verifyAuthentication({
      response: { id: "AQI", rawId: "AQI", type: "public-key", response: { clientDataJSON: b64(new TextEncoder().encode(JSON.stringify({ type: "webauthn.get", challenge: "c", origin: "https://example.com" }))), authenticatorData: auth, signature: signature } },
      expectedChallenge: "c", expectedOrigin: "https://example.com", expectedRpId: "example.com",
      passkey: { id: "AQI", publicKey: publicKey, algorithm: -8, signCount: 0 },
    });
    return "accepted";
  } catch (e) {
    return e.code + " " + e.message;
  }
}
function tally(what: string, results: Ref<string[]>): void {
  const taken = results.filter((r) => r === "accepted").length;
  const others = results.filter((r) => r !== "accepted" && !r.startsWith("malformed ")).length;
  console.log(what + " cut short: " + String(taken) + " accepted, " + String(others) + " not malformed");
}
function main(): void throws TypeError {
  const pair = generateKeyPairSync("ed25519");
  const x = u8.fromBase64(pair.publicKey.export({ format: "jwk" }).x, { alphabet: "base64url" });
  const key = joined(bytes(164, 1, 1, 3, 39, 32, 6, 33, 88, 32), x);
  const auth = authData(65, key);
  const whole = wrapped(auth);
  console.log("whole: " + given(whole));
  let cut: string[] = [];
  for (let n: i64 = 0; n < (whole.length as i64); n++) cut.push(given(whole.slice(0, n)));
  tally("attestation", cut);
  let short: string[] = [];
  for (let n: i64 = 0; n < (auth.length as i64); n++) short.push(given(wrapped(auth.slice(0, n))));
  tally("authenticator data", short);

  console.log("empty: " + given([]));
  console.log("not a map: " + given(bytes(1)));
  console.log("no format: " + given(joined(bytes(161, "hauthData", 88, auth.length as i64), auth)));
  console.log("another format: " + given(joined(bytes(162, "cfmt", "fpacked", "hauthData", 88, auth.length as i64), auth)));
  console.log("no authData: " + given(bytes(161, "cfmt", "dnone")));
  console.log("authData as text: " + given(bytes(162, "cfmt", "dnone", "hauthData", "dnone")));
  console.log("nested too deep: " + given(new Array(5000).fill(129 as u8)));
  console.log("more entries than bytes: " + given(bytes(187, 127, 255, 255, 255, 255, 255, 255, 255, 1)));
  console.log("a string past the end: " + given(bytes(161, 88, 200, 1)));
  console.log("a length of 2^63: " + given(bytes(161, 91, 128, 0, 0, 0, 0, 0, 0, 0, 1)));
  console.log("a length of 2^63 - 1: " + given(bytes(161, 91, 127, 255, 255, 255, 255, 255, 255, 255, 1)));
  console.log("a length cut short: " + given(bytes(185, 1)));
  console.log("an indefinite length: " + given(bytes(191, "cfmt", "dnone", 255)));
  console.log("a tag: " + given(bytes(193, 160)));
  console.log("a float: " + given(bytes(161, "cfmt", 249, 60, 0)));
  console.log("no credential flag: " + given(wrapped(authData(1, key))));
  let long = auth.clone();
  long[53] = 255;
  console.log("a credential ID past the end: " + given(wrapped(long)));
  console.log("a key with no algorithm: " + given(wrapped(authData(65, joined(bytes(163, 1, 1, 32, 6, 33, 88, 32), x)))));
  console.log("a key with no x: " + given(wrapped(authData(65, bytes(163, 1, 1, 3, 39, 32, 6)))));
  console.log("a key that is no map: " + given(wrapped(authData(65, bytes(1)))));
  console.log("a key of another algorithm: " + given(wrapped(authData(65, joined(bytes(164, 1, 1, 3, 40, 32, 6, 33, 88, 32), x)))));
  console.log("a key of another curve: " + given(wrapped(authData(65, joined(bytes(164, 1, 1, 3, 39, 32, 7, 33, 88, 32), x)))));
  console.log("a key of another type: " + given(wrapped(authData(65, joined(bytes(164, 1, 2, 3, 39, 32, 6, 33, 88, 32), x)))));
  const jwk = generateKeyPairSync("ec", { namedCurve: "P-256" }).publicKey.export({ format: "jwk" });
  const px = u8.fromBase64(jwk.x, { alphabet: "base64url" });
  const py = u8.fromBase64(jwk.y ?? "", { alphabet: "base64url" });
  const p256 = (kty: i64, crv: i64): string => given(wrapped(authData(65, joined(joined(bytes(165, 1, kty, 3, 38, 32, crv, 33, 88, 32), px), joined(bytes(34, 88, 32), py)))));
  console.log("a P-256 key: " + p256(2, 1));
  console.log("a P-256 key of another type: " + p256(1, 1));
  console.log("a P-256 key of another curve: " + p256(2, 2));
  const flat: u8[] = new Array(32).fill(1 as u8);
  const point = joined(joined(bytes(165, 1, 2, 3, 38, 32, 1, 33, 88, 32), flat), joined(bytes(34, 88, 32), flat));
  console.log("a point off the curve: " + given(wrapped(authData(65, point))).split(" ")[0]);
  console.log("not base64url: " + register("a+/=", CLIENT));
  console.log("client data not base64url: " + register(b64(whole), "{}"));
  console.log("client data not JSON: " + register(b64(whole), "AQI").split(" ")[0]);
  const pem = pair.publicKey.export({ format: "pem" });
  console.log("login data too short: " + login(b64(auth.slice(0, 36)), "AQI", pem));
  console.log("login signature not base64url: " + login(b64(auth), "!", pem));
  console.log("a stored key that is none: " + login(b64(auth), "AQI", "a key").split(" ")[0]);
}
// case: webauthn_with_no_other_crypto_import
// expect: example.com 43 -7 -8
// expect: malformed
import { registrationOptions, verifyAuthentication, WebAuthnError } from "std:webauthn";
function main(): void {
  const o = registrationOptions({ rpId: "example.com", rpName: "Example", userId: "7", userName: "ann" });
  console.log(o.rp.id, o.challenge.length, o.pubKeyCredParams[0].alg, o.pubKeyCredParams[1].alg);
  try {
    verifyAuthentication({
      response: { id: "other", rawId: "other", type: "public-key", response: { clientDataJSON: "", authenticatorData: "", signature: "" } },
      expectedChallenge: o.challenge,
      expectedOrigin: "https://example.com",
      expectedRpId: "example.com",
      passkey: { id: "mine", publicKey: "", algorithm: -7, signCount: 0 },
    });
  } catch (e) {
    console.log(e.code);
  }
}
