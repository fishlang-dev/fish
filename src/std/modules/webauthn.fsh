import {
  createPublicKey,
  randomBytes,
  sha256,
  verify,
  type JsonWebKey,
} from "std:crypto";

// WebAuthn passkeys, as the W3C's Web Authentication Level 3 has a relying party verify them:
// options for navigator.credentials.create() and get(), and the checks on what the browser sends
// back. Attestation is "none": a passkey is trusted as the key it registers, not by its maker.
// ES256 (P-256) and EdDSA (Ed25519) keys are taken.

// What a step's check refused, with a code: "malformed" for a response that can't be read,
// "type", "challenge", "origin" or "rpId" for one made for another ceremony, site or request,
// "user" for one without the user's presence or verification, "algorithm" for a key it doesn't
// take, "signature", or "counter" for a sign count that went backwards, which a cloned
// authenticator shows.
export class WebAuthnError {
  name: string = "WebAuthnError";
  message: string;
  code: string;
  constructor(code: string, message: string) {
    this.code = code;
    this.message = message;
  }
}

// The relying party: rpId is the site's domain, as "example.com"; origin the page's origin, as
// "https://example.com".
export type RegistrationOptionsInput = {
  rpId: string;
  rpName: string;
  userId: string;
  userName: string;
  userDisplayName?: string;
  excludeCredentials?: string[];
  timeout?: i64;
};
export type AuthenticationOptionsInput = {
  rpId: string;
  allowCredentials?: string[];
  timeout?: i64;
};
export type PublicKeyCredentialParameters = { type: string; alg: i64 };
export type CredentialDescriptor = { type: string; id: string };
// navigator.credentials.create()'s publicKey options as JSON, every binary value in base64url, as
// PublicKeyCredential.parseCreationOptionsFromJSON takes them.
export type RegistrationOptions = {
  challenge: string;
  rp: { id: string; name: string };
  user: { id: string; name: string; displayName: string };
  pubKeyCredParams: PublicKeyCredentialParameters[];
  timeout: i64;
  attestation: string;
  excludeCredentials: CredentialDescriptor[];
  authenticatorSelection: { residentKey: string; userVerification: string };
};
export type AuthenticationOptions = {
  challenge: string;
  rpId: string;
  timeout: i64;
  allowCredentials: CredentialDescriptor[];
  userVerification: string;
};
// What the browser's credential.toJSON() gives, every binary value in base64url.
export type RegistrationResponse = {
  id: string;
  rawId: string;
  type: string;
  response: { clientDataJSON: string; attestationObject: string };
};
export type AuthenticationResponse = {
  id: string;
  rawId: string;
  type: string;
  response: {
    clientDataJSON: string;
    authenticatorData: string;
    signature: string;
    userHandle?: string;
  };
};
// What to store for a registered passkey: its ID, its public key as PEM, the algorithm, and its
// sign count, which each login checks and updates.
export type Passkey = {
  id: string;
  publicKey: string;
  algorithm: i64;
  signCount: i64;
};
export type VerifyRegistrationInput = {
  response: RegistrationResponse;
  expectedChallenge: string;
  expectedOrigin: string;
  expectedRpId: string;
  requireUserVerification?: boolean;
};
export type VerifyAuthenticationInput = {
  response: AuthenticationResponse;
  expectedChallenge: string;
  expectedOrigin: string;
  expectedRpId: string;
  passkey: Passkey;
  requireUserVerification?: boolean;
};

const __ES256: i64 = -7;
const __EDDSA: i64 = -8;

// Options for registering a passkey, with a fresh 32-byte challenge to keep, in the user's
// session, until the response comes back. userId is an opaque ID, not the user's name or email.
export function registrationOptions(
  input: RegistrationOptionsInput,
): RegistrationOptions {
  let exclude: CredentialDescriptor[] = [];
  if (input.excludeCredentials !== null)
    for (const id of input.excludeCredentials!)
      exclude.push({ type: "public-key", id: id.clone() });
  return {
    challenge: __waB64(randomBytes(32)),
    rp: { id: input.rpId, name: input.rpName },
    user: {
      id: __waB64(new TextEncoder().encode(input.userId)),
      name: input.userName.clone(),
      displayName: input.userDisplayName ?? input.userName,
    },
    pubKeyCredParams: [
      { type: "public-key", alg: __ES256 },
      { type: "public-key", alg: __EDDSA },
    ],
    timeout: input.timeout ?? 300000,
    attestation: "none",
    excludeCredentials: exclude,
    authenticatorSelection: {
      residentKey: "preferred",
      userVerification: "preferred",
    },
  };
}

// Options for logging in with a passkey, with a fresh challenge; allowCredentials narrows it to a
// known user's passkeys, and leaving it out lets the browser offer any for the site.
export function authenticationOptions(
  input: AuthenticationOptionsInput,
): AuthenticationOptions {
  let allow: CredentialDescriptor[] = [];
  if (input.allowCredentials !== null)
    for (const id of input.allowCredentials!)
      allow.push({ type: "public-key", id: id.clone() });
  return {
    challenge: __waB64(randomBytes(32)),
    rpId: input.rpId,
    timeout: input.timeout ?? 300000,
    allowCredentials: allow,
    userVerification: "preferred",
  };
}

// The passkey a registration response creates, once its client data is for this challenge and
// origin, its authenticator data for this rpId with the user present, and its key one taken.
export function verifyRegistration(
  input: VerifyRegistrationInput,
): Passkey throws WebAuthnError {
  __waClient(
    input.response.response.clientDataJSON,
    "webauthn.create",
    input.expectedChallenge,
    input.expectedOrigin,
  );
  const attestation = __waCbor(
    __waBytes(input.response.response.attestationObject, "attestationObject"),
    "attestationObject",
  );
  if (attestation.kind !== "map")
    throw new WebAuthnError(
      "malformed",
      "the attestationObject isn't a CBOR map",
    );
  const fmt = __waField(attestation, "fmt");
  if (fmt === null || fmt.kind !== "text" || fmt.text !== "none")
    throw new WebAuthnError(
      "malformed",
      "the attestation isn't of format 'none', the only one taken; ask for attestation 'none'",
    );
  const auth = __waField(attestation, "authData");
  if (auth === null || auth.kind !== "bytes")
    throw new WebAuthnError(
      "malformed",
      "the attestationObject has no authData",
    );
  const data = auth.bytes.clone();
  const flags = __waAuthData(
    data,
    input.expectedRpId,
    input.requireUserVerification ?? false,
  );
  if ((flags & 64) === 0 || data.length < 55)
    throw new WebAuthnError(
      "malformed",
      "the authenticator data holds no credential",
    );
  const idLength = ((data[53] as i64) << 8) | (data[54] as i64);
  if ((data.length as i64) < 55 + idLength)
    throw new WebAuthnError(
      "malformed",
      "the authenticator data's credential ID runs past its end",
    );
  const id = __waB64(data.slice(55, 55 + idLength));
  if (id !== input.response.id)
    throw new WebAuthnError(
      "malformed",
      "the response's id isn't the credential's",
    );
  const key = __waCbor(data.slice(55 + idLength), "credential public key");
  const [pem, algorithm] = __waKey(key);
  return {
    id: id,
    publicKey: pem,
    algorithm: algorithm,
    signCount: __waCount(data),
  };
}

// The passkey's new sign count, once a login response is for this challenge, origin and rpId,
// with the user present, and signed by the passkey's key. Store it over the old one.
export function verifyAuthentication(
  input: VerifyAuthenticationInput,
): i64 throws WebAuthnError {
  if (input.response.id !== input.passkey.id)
    throw new WebAuthnError(
      "malformed",
      "the response is for another passkey than the one given",
    );
  const client = __waBytes(
    input.response.response.clientDataJSON,
    "clientDataJSON",
  );
  __waClient(
    input.response.response.clientDataJSON,
    "webauthn.get",
    input.expectedChallenge,
    input.expectedOrigin,
  );
  const data = __waBytes(
    input.response.response.authenticatorData,
    "authenticatorData",
  );
  __waAuthData(
    data,
    input.expectedRpId,
    input.requireUserVerification ?? false,
  );
  let signed = data.clone();
  for (const b of sha256(client)) signed.push(b);
  const signature = __waBytes(input.response.response.signature, "signature");
  let ok = false;
  try {
    const key = createPublicKey(input.passkey.publicKey.clone());
    ok = verify(
      input.passkey.algorithm === __ES256 ? "sha256" : null,
      signed,
      key,
      signature,
    );
  } catch (e) {
    throw new WebAuthnError(
      "algorithm",
      "the stored passkey's public key can't be read: " + e.message,
    );
  }
  if (!ok)
    throw new WebAuthnError(
      "signature",
      "the response's signature doesn't match the passkey",
    );
  const count = __waCount(data);
  // An authenticator that keeps no counter sends 0 every time; one that does only goes up.
  if (
    (count !== 0 || input.passkey.signCount !== 0) &&
    count <= input.passkey.signCount
  )
    throw new WebAuthnError(
      "counter",
      "the passkey's sign count went from " +
        String(input.passkey.signCount) +
        " to " +
        String(count) +
        ", which a cloned authenticator shows",
    );
  return count;
}

type __waClientData = {
  type: string;
  challenge: string;
  origin: string;
  crossOrigin?: boolean;
};

// Checks clientDataJSON: the ceremony's type, the challenge sent, and the page's origin.
function __waClient(
  encoded: string,
  type: string,
  challenge: string,
  origin: string,
): void throws WebAuthnError {
  const text = new TextDecoder().decode(__waBytes(encoded, "clientDataJSON"));
  let parsed: __waClientData | null = null;
  try {
    parsed = JSON.parse<__waClientData>(text);
  } catch (e) {
    throw new WebAuthnError(
      "malformed",
      "the clientDataJSON isn't the JSON a browser sends: " + e.message,
    );
  }
  const c = parsed!;
  if (c.type !== type)
    throw new WebAuthnError(
      "type",
      "the response is for '" + c.type + "', not '" + type + "'",
    );
  if (c.challenge !== challenge)
    throw new WebAuthnError(
      "challenge",
      "the response's challenge isn't the one sent",
    );
  if (c.origin !== origin)
    throw new WebAuthnError(
      "origin",
      "the response comes from '" + c.origin + "', not '" + origin + "'",
    );
  if (c.crossOrigin === true)
    throw new WebAuthnError(
      "origin",
      "the response was made in a cross-origin frame",
    );
}

// Checks authenticator data's rpId hash and user flags, giving the flags.
function __waAuthData(
  data: Ref<u8[]>,
  rpId: string,
  verification: boolean,
): i64 throws WebAuthnError {
  if (data.length < 37)
    throw new WebAuthnError(
      "malformed",
      "the authenticator data is under 37 bytes",
    );
  const hash = sha256(rpId);
  for (let i: usize = 0; i < 32; i++)
    if (data[i] !== hash[i])
      throw new WebAuthnError(
        "rpId",
        "the authenticator data is for another rpId than '" + rpId + "'",
      );
  const flags = data[32] as i64;
  if ((flags & 1) === 0)
    throw new WebAuthnError(
      "user",
      "the authenticator didn't see the user present",
    );
  if (verification && (flags & 4) === 0)
    throw new WebAuthnError("user", "the authenticator didn't verify the user");
  return flags;
}

function __waCount(data: Ref<u8[]>): i64 {
  return (
    ((data[33] as i64) << 24) |
    ((data[34] as i64) << 16) |
    ((data[35] as i64) << 8) |
    (data[36] as i64)
  );
}

// A COSE key as PEM, with its algorithm: EC2 on P-256 for ES256, OKP on Ed25519 for EdDSA.
function __waKey(key: Ref<__waValue>): [string, i64] throws WebAuthnError {
  const kty = __waInt(key, 1);
  const alg = __waInt(key, 3);
  const crv = __waInt(key, -1);
  const x = __waKeyBytes(key, -2);
  let jwk: JsonWebKey = { kty: "", crv: "", x: __waB64(x) };
  if (kty === 2 && alg === __ES256 && crv === 1) {
    jwk.kty = "EC";
    jwk.crv = "P-256";
    jwk.y = __waB64(__waKeyBytes(key, -3));
  } else if (kty === 1 && alg === __EDDSA && crv === 6) {
    jwk.kty = "OKP";
    jwk.crv = "Ed25519";
  } else
    throw new WebAuthnError(
      "algorithm",
      "the passkey's key isn't ES256 on P-256 or EdDSA on Ed25519",
    );
  try {
    return [
      createPublicKey({ key: jwk, format: "jwk" }).export({ format: "pem" }),
      alg,
    ];
  } catch (e) {
    throw new WebAuthnError(
      "algorithm",
      "the passkey's key isn't a valid one: " + e.message,
    );
  }
}

function __waInt(map: Ref<__waValue>, label: i64): i64 throws WebAuthnError {
  for (const [k, v] of map.entries)
    if (k.kind === "int" && k.int === label && v.kind === "int") return v.int;
  throw new WebAuthnError(
    "malformed",
    "the COSE key has no integer under " + String(label),
  );
}

function __waKeyBytes(
  map: Ref<__waValue>,
  label: i64,
): u8[] throws WebAuthnError {
  for (const [k, v] of map.entries)
    if (k.kind === "int" && k.int === label && v.kind === "bytes")
      return v.bytes.clone();
  throw new WebAuthnError(
    "malformed",
    "the COSE key has no bytes under " + String(label),
  );
}

function __waField(map: Ref<__waValue>, name: string): __waValue | null {
  for (const [k, v] of map.entries)
    if (k.kind === "text" && k.text === name) return v.clone();
  return null;
}

// A CBOR value, as much of RFC 8949 as WebAuthn's structures use: integers, byte and text
// strings, arrays and maps, held in one shape so it can nest.
type __waValue = {
  kind: "int" | "bytes" | "text" | "array" | "map" | "simple";
  int: i64;
  bytes: u8[];
  text: string;
  items: __waValue[];
  entries: [__waValue, __waValue][];
};

function __waCbor(
  bytes: Ref<u8[]>,
  what: string,
): __waValue throws WebAuthnError {
  let at: i64 = 0;
  return __waItem(bytes, at, what, 0);
}

function __waItem(
  bytes: Ref<u8[]>,
  at: Mut<i64>,
  what: string,
  depth: i64,
): __waValue throws WebAuthnError {
  if (depth > 8 || at >= (bytes.length as i64))
    throw new WebAuthnError(
      "malformed",
      "the " + what + " isn't well-formed CBOR",
    );
  const head = bytes[at as usize] as i64;
  at = at + 1;
  const major = head >> 5;
  const minor = head & 31;
  let n: i64 = minor;
  if (minor >= 24) {
    const size: i64 =
      minor === 24
        ? 1
        : minor === 25
          ? 2
          : minor === 26
            ? 4
            : minor === 27
              ? 8
              : 0;
    if (
      size === 0 ||
      at + size > (bytes.length as i64) ||
      (size === 8 && ((bytes[at as usize] as i64) & 128) !== 0)
    )
      throw new WebAuthnError(
        "malformed",
        "the " + what + " uses CBOR WebAuthn doesn't",
      );
    n = 0;
    for (let i: i64 = 0; i < size; i++)
      n = (n << 8) | (bytes[(at + i) as usize] as i64);
    at = at + size;
  }
  let v: __waValue = {
    kind: "int",
    int: 0,
    bytes: [],
    text: "",
    items: [],
    entries: [],
  };
  if (major === 0) v.int = n;
  else if (major === 1) v.int = -1 - n;
  else if (major === 2 || major === 3) {
    if (n > (bytes.length as i64) - at)
      throw new WebAuthnError(
        "malformed",
        "the " + what + "'s CBOR runs past its end",
      );
    const piece = bytes.slice(at, at + n);
    at = at + n;
    if (major === 2) {
      v.kind = "bytes";
      v.bytes = piece;
    } else {
      v.kind = "text";
      v.text = new TextDecoder().decode(piece);
    }
  } else if (major === 4) {
    v.kind = "array";
    for (let i: i64 = 0; i < n; i++)
      v.items.push(__waItem(bytes, at, what, depth + 1));
  } else if (major === 5) {
    v.kind = "map";
    for (let i: i64 = 0; i < n; i++) {
      const k = __waItem(bytes, at, what, depth + 1);
      const value = __waItem(bytes, at, what, depth + 1);
      v.entries.push([k, value]);
    }
  } else if (major === 7 && minor < 24) v.kind = "simple";
  else
    throw new WebAuthnError(
      "malformed",
      "the " + what + " uses CBOR WebAuthn doesn't",
    );
  return v;
}

function __waB64(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

function __waBytes(text: string, what: string): u8[] throws WebAuthnError {
  try {
    return u8.fromBase64(text, { alphabet: "base64url" });
  } catch (e) {
    throw new WebAuthnError("malformed", "the " + what + " isn't base64url");
  }
}
