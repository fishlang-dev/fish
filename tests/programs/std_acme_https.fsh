// expect: tos: ok
// expect: alpn_csr: ok
// expect: http01_file_store: ok
// expect: memory_store: ok
// expect: renewal_health: ok

import {
  ACME_IDENTIFIER_OID,
  ACME_TLS_ALPN_PROTOCOL,
  AcmeClient,
  AcmeManager,
  FileAcmeStore,
  LETS_ENCRYPT_DIRECTORY,
  LETS_ENCRYPT_STAGING_DIRECTORY,
  MemoryAcmeStore,
  acmeHealthCheck,
  acmeStatus,
  buildCsrDer,
  buildSelfSignedCertPem,
  buildTlsAlpn01CertPem,
  computeJwkThumbprint,
  computeTlsAlpn01Digest,
  parseCertExpiryMs,
  validateAcmeOptions,
} from "std:acme";
import { generateKeyPairSync, sha256, sign } from "std:crypto";
import { mkdtempSync, readdirSync, rmSync, statSync } from "std:fs";
import { health } from "std:health";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { X509Certificate } from "std:tls";

type JwsEnvelope = {
  protected: string;
  payload: string;
  signature: string;
};

type JwsHeader = {
  alg: string;
  nonce: string;
  url: string;
  kid?: string;
  jwk?: { crv: string; kty: string; x: string; y: string };
};

type OrderRequest = {
  identifiers: { type: string; value: string }[];
};

type FinalizeRequest = {
  csr: string;
};

type MockOrder = {
  id: string;
  domain: string;
  token: string;
  authzStatus: string;
  orderStatus: string;
  certPem: string;
};

type MockState = {
  nonceSeq: i64;
  validNonces: Set<string>;
  injectBadNonce: boolean;
  badNonceSent: i64;
  failNextOrder: boolean;
  accountThumbprint: string;
  orderSeq: i64;
  orders: Map<string, MockOrder>;
  httpChallengePort: i64;
  http01Verified: i64;
  certValidSeconds: i64;
  issuedCerts: i64;
};

function decodeB64UrlBytes(b64: string): u8[] throws TypeError {
  return u8.fromBase64(b64, { alphabet: "base64url" });
}

function decodeB64UrlText(b64: string): string throws TypeError {
  const bytes = decodeB64UrlBytes(b64);
  return new TextDecoder().decode(bytes);
}

// Reads one ASN.1 DER TLV at offset `at`, returning [headerLen, contentLen].
function derTlv(buf: Ref<u8[]>, at: usize): [usize, usize] {
  if (at + 2 > buf.length) return [0, 0];
  const lb = buf[at + 1] as usize;
  if (lb < 128) return [2, lb];
  const nbytes = lb & 0x7f;
  if (at + 2 + nbytes > buf.length) return [0, 0];
  let len: usize = 0;
  for (let i: usize = 0; i < nbytes; i++) {
    len = (len << 8) | (buf[at + 2 + i] as usize);
  }
  return [2 + nbytes, len];
}

// Extracts the SubjectPublicKeyInfo DER bytes from a PKCS#10 CSR DER.
function csrSpkiDer(csrDer: Ref<u8[]>): u8[] {
  const [h0, _l0] = derTlv(csrDer, 0);
  // CertificationRequestInfo SEQUENCE starts at h0.
  const [h1, _l1] = derTlv(csrDer, h0);
  let pos = h0 + h1;
  // Skip version INTEGER.
  const [hv, lv] = derTlv(csrDer, pos);
  pos += hv + lv;
  // Skip subject Name SEQUENCE.
  const [hs, ls] = derTlv(csrDer, pos);
  pos += hs + ls;
  // Next element is SubjectPublicKeyInfo SEQUENCE.
  const [hp, lp] = derTlv(csrDer, pos);
  return csrDer.slice(pos as i64, (pos + hp + lp) as i64);
}

function derLenBytes(len: i64): u8[] {
  if (len < 128) return [len as u8];
  if (len < 256) return [0x81 as u8, len as u8];
  return [0x82 as u8, ((len >> 8) & 0xff) as u8, (len & 0xff) as u8];
}

function derWrap(tag: u8, content: Ref<u8[]>): u8[] {
  const lb = derLenBytes(content.length as i64);
  let out: u8[] = [tag];
  for (const b of lb) out.push(b);
  for (const b of content) out.push(b);
  return out;
}

function derCat(parts: Ref<u8[][]>): u8[] {
  let out: u8[] = [];
  for (const p of parts) for (const b of p) out.push(b);
  return out;
}

function derSeq(parts: Ref<u8[][]>): u8[] {
  return derWrap(0x30 as u8, derCat(parts));
}

function derPad2(n: i64): string {
  return n < 10 ? "0" + String(n) : String(n);
}

function derUtcTime(ms: i64): u8[] {
  const d = new Date(ms);
  const s =
    derPad2(d.getUTCFullYear() % 100) +
    derPad2(d.getUTCMonth() + 1) +
    derPad2(d.getUTCDate()) +
    derPad2(d.getUTCHours()) +
    derPad2(d.getUTCMinutes()) +
    derPad2(d.getUTCSeconds()) +
    "Z";
  return derWrap(0x17 as u8, new TextEncoder().encode(s));
}

// Issues an X.509 v3 certificate PEM embedding the CSR's SubjectPublicKeyInfo, signed by caKey.
function issueCertForCsr(
  domain: string,
  csrB64Url: string,
  validSecs: i64,
): string throws TypeError {
  const csrDer = decodeB64UrlBytes(csrB64Url);
  const spkiDer = csrSpkiDer(csrDer);
  const caPair = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const version = derWrap(0xa0 as u8, derWrap(0x02 as u8, [2 as u8]));
  const serial = derWrap(0x02 as u8, [
    0x01 as u8,
    0x23 as u8,
    0x45 as u8,
    0x67 as u8,
  ]);
  // ecdsa-with-SHA256 OID 1.2.840.10045.4.3.2
  const algId = derSeq([
    derWrap(0x06 as u8, [
      0x2a as u8,
      0x86 as u8,
      0x48 as u8,
      0xce as u8,
      0x3d as u8,
      0x04 as u8,
      0x03 as u8,
      0x02 as u8,
    ]),
  ]);
  // CN=<domain>
  const cnOid = derWrap(0x06 as u8, [0x55 as u8, 0x04 as u8, 0x03 as u8]);
  const cnAtv = derSeq([
    cnOid,
    derWrap(0x0c as u8, new TextEncoder().encode(domain)),
  ]);
  const subject = derSeq([derWrap(0x31 as u8, cnAtv)]);
  const now = Date.now();
  const validity = derSeq([
    derUtcTime(now - 60000),
    derUtcTime(now + validSecs * 1000),
  ]);
  // SAN extension OID 2.5.29.17
  const sanOid = derWrap(0x06 as u8, [0x55 as u8, 0x1d as u8, 0x11 as u8]);
  const dnsName = derWrap(0x82 as u8, new TextEncoder().encode(domain));
  const sanExt = derSeq([sanOid, derWrap(0x04 as u8, derSeq([dnsName]))]);
  const extensions = derWrap(0xa3 as u8, derSeq([sanExt]));
  const tbs = derSeq([
    version,
    serial,
    algId.clone(),
    subject.clone(),
    validity,
    subject,
    spkiDer,
    extensions,
  ]);
  const sig = sign("sha256", tbs.clone(), caPair.privateKey);
  let bitStr: u8[] = [0 as u8];
  for (const b of sig) bitStr.push(b);
  const certDer = derSeq([tbs, algId, derWrap(0x03 as u8, bitStr)]);
  const b64 = certDer.toBase64();
  let lines: string[] = ["-----BEGIN CERTIFICATE-----"];
  let at: i64 = 0;
  const total = b64.length as i64;
  while (at < total) {
    const end = at + 64 < total ? at + 64 : total;
    lines.push(b64.slice(at, end));
    at = end;
  }
  lines.push("-----END CERTIFICATE-----");
  return lines.join("\n") + "\n";
}

function jwkThumbprintFromObj(jwk: {
  crv: string;
  kty: string;
  x: string;
  y: string;
}): string {
  const canonical =
    '{"crv":' +
    JSON.stringify(jwk.crv) +
    ',"kty":' +
    JSON.stringify(jwk.kty) +
    ',"x":' +
    JSON.stringify(jwk.x) +
    ',"y":' +
    JSON.stringify(jwk.y) +
    "}";
  return sha256(canonical).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
}

async function startMockPebble(
  state: shared<{ lock: Lock<MockState> }>,
): Promise<HttpServer> throws IoError {
  const baseHolder = shared({
    url: new Lock<{ value: string }>({ value: "" }),
  });
  const st = state.clone();
  const bh = baseHolder.clone();

  const server = await serve(
    { hostname: "127.0.0.1", port: 0 },
    async (req: Request): Promise<Response> => {
      const base = bh.url.update((u) => u.value.clone());
      let path = req.url;
      const schemeIdx = path.indexOf("://");
      if (schemeIdx >= 0) {
        const slash = path.indexOf("/", schemeIdx + 3);
        path = slash >= 0 ? path.slice(slash) : "/";
      }

      const nextNonce = (): string =>
        st.lock.update((s): string => {
          s.nonceSeq = s.nonceSeq + 1;
          const n = "pebble-nonce-" + String(s.nonceSeq);
          s.validNonces.add(n.clone());
          return n;
        });

      const jsonRes = (
        status: i64,
        body: string,
        location: string = "",
      ): Response => {
        let res = new Response(body, { status: status });
        res.headers.set("content-type", "application/json");
        res.headers.set("replay-nonce", nextNonce());
        if (location.length > 0) res.headers.set("location", location);
        return res;
      };

      if (path === "/directory" && req.method === "GET") {
        return jsonRes(
          200,
          JSON.stringify({
            newNonce: base + "/nonce",
            newAccount: base + "/new-account",
            newOrder: base + "/new-order",
            revokeCert: base + "/revoke",
          }),
        );
      }

      if (path === "/nonce") {
        let res = new Response("", { status: 200 });
        res.headers.set("replay-nonce", nextNonce());
        return res;
      }

      const rawBody = await req.text();
      let env: JwsEnvelope;
      let hdr: JwsHeader;
      try {
        env = JSON.parse<JwsEnvelope>(rawBody);
        hdr = JSON.parse<JwsHeader>(decodeB64UrlText(env.protected));
      } catch (_e) {
        return jsonRes(
          400,
          '{"type":"urn:ietf:params:acme:error:malformed","detail":"invalid JWS"}',
        );
      }

      if (hdr.alg !== "ES256") {
        return jsonRes(
          400,
          '{"type":"urn:ietf:params:acme:error:badSignatureAlgorithm","detail":"expected ES256"}',
        );
      }

      const nonceOk = st.lock.update((s): boolean => {
        if (!s.validNonces.has(hdr.nonce)) return false;
        s.validNonces.delete(hdr.nonce);
        return true;
      });
      if (!nonceOk) {
        return jsonRes(
          400,
          '{"type":"urn:ietf:params:acme:error:badNonce","detail":"invalid nonce"}',
        );
      }

      if (path === "/new-account") {
        const jwk = hdr.jwk;
        if (jwk === null || jwk === undefined) {
          return jsonRes(
            400,
            '{"type":"urn:ietf:params:acme:error:malformed","detail":"missing jwk"}',
          );
        }
        const tp = jwkThumbprintFromObj(jwk);
        st.lock.update((s) => {
          s.accountThumbprint = tp;
        });
        return jsonRes(201, '{"status":"valid"}', base + "/acct/1");
      }

      if (path === "/new-order") {
        const badNonce = st.lock.update((s): boolean => {
          if (s.injectBadNonce) {
            s.injectBadNonce = false;
            s.badNonceSent = s.badNonceSent + 1;
            return true;
          }
          return false;
        });
        if (badNonce) {
          return jsonRes(
            400,
            '{"type":"urn:ietf:params:acme:error:badNonce","detail":"injected badNonce"}',
          );
        }

        const shouldFail = st.lock.update((s) => s.failNextOrder);
        if (shouldFail) {
          return jsonRes(
            503,
            '{"type":"urn:ietf:params:acme:error:serverInternal","detail":"simulated CA outage"}',
          );
        }

        let orderReq: OrderRequest;
        try {
          orderReq = JSON.parse<OrderRequest>(decodeB64UrlText(env.payload));
        } catch (_e) {
          return jsonRes(400, '{"detail":"invalid order payload"}');
        }
        const domain = orderReq.identifiers[0].value;
        const orderId = st.lock.update((s): string => {
          s.orderSeq = s.orderSeq + 1;
          const id = String(s.orderSeq);
          const tok = "tok_" + id + "_abcdef0123456789";
          s.orders.set(id.clone(), {
            id: id.clone(),
            domain: domain.clone(),
            token: tok,
            authzStatus: "pending",
            orderStatus: "pending",
            certPem: "",
          });
          return id;
        });
        return jsonRes(
          201,
          JSON.stringify({
            status: "pending",
            authorizations: [base + "/authz/" + orderId],
            finalize: base + "/finalize/" + orderId,
          }),
          base + "/order/" + orderId,
        );
      }

      if (path.startsWith("/authz/")) {
        const id = path.slice("/authz/".length as i64);
        const info = st.lock.update((s): MockOrder | null => {
          const o = s.orders.get(id);
          if (o === undefined) return null;
          return {
            id: o.id.clone(),
            domain: o.domain.clone(),
            token: o.token.clone(),
            authzStatus: o.authzStatus.clone(),
            orderStatus: o.orderStatus.clone(),
            certPem: o.certPem.clone(),
          };
        });
        if (info === null) return jsonRes(404, '{"detail":"not found"}');
        return jsonRes(
          200,
          JSON.stringify({
            status: info.authzStatus,
            identifier: { type: "dns", value: info.domain },
            challenges: [
              {
                type: "http-01",
                url: base + "/challenge/" + id,
                token: info.token,
                status: info.authzStatus,
              },
              {
                type: "tls-alpn-01",
                url: base + "/challenge-alpn/" + id,
                token: info.token,
                status: info.authzStatus,
              },
            ],
          }),
        );
      }

      if (path.startsWith("/challenge/")) {
        const id = path.slice("/challenge/".length as i64);
        const snap = st.lock.update((s) => {
          const o = s.orders.get(id);
          return {
            found: o !== undefined,
            token: o !== undefined ? o.token.clone() : "",
            port: s.httpChallengePort,
            thumbprint: s.accountThumbprint.clone(),
          };
        });
        if (!snap.found) return jsonRes(404, '{"detail":"not found"}');
        const expected = snap.token + "." + snap.thumbprint;
        let ok = false;
        try {
          const chRes = await fetch(
            "http://127.0.0.1:" +
              String(snap.port) +
              "/.well-known/acme-challenge/" +
              snap.token,
          );
          const got = await chRes.text();
          ok = chRes.status === 200 && got === expected;
        } catch (_e) {
          ok = false;
        }
        st.lock.update((s) => {
          const prev = s.orders.get(id);
          if (prev !== undefined) {
            s.orders.set(id.clone(), {
              id: prev.id.clone(),
              domain: prev.domain.clone(),
              token: prev.token.clone(),
              authzStatus: ok ? "valid" : "invalid",
              orderStatus: ok ? "ready" : prev.orderStatus.clone(),
              certPem: prev.certPem.clone(),
            });
            if (ok) s.http01Verified = s.http01Verified + 1;
          }
        });
        return jsonRes(
          200,
          JSON.stringify({
            type: "http-01",
            url: base + "/challenge/" + id,
            token: snap.token,
            status: ok ? "valid" : "invalid",
          }),
        );
      }

      if (path.startsWith("/finalize/")) {
        const id = path.slice("/finalize/".length as i64);
        let finReq: FinalizeRequest;
        try {
          finReq = JSON.parse<FinalizeRequest>(decodeB64UrlText(env.payload));
        } catch (_e) {
          return jsonRes(400, '{"detail":"invalid finalize payload"}');
        }
        if (finReq.csr.length === 0) {
          return jsonRes(
            400,
            '{"type":"urn:ietf:params:acme:error:badCSR","detail":"empty CSR"}',
          );
        }
        const meta = st.lock.update((s) => {
          const o = s.orders.get(id);
          return {
            found: o !== undefined,
            domain: o !== undefined ? o.domain.clone() : "",
            validSecs: s.certValidSeconds,
          };
        });
        if (!meta.found) return jsonRes(404, '{"detail":"not found"}');
        let certPem = "";
        try {
          certPem = issueCertForCsr(meta.domain, finReq.csr, meta.validSecs);
        } catch (_e) {
          return jsonRes(500, '{"detail":"cert build failed"}');
        }
        st.lock.update((s) => {
          const prev = s.orders.get(id);
          if (prev !== undefined) {
            s.orders.set(id.clone(), {
              id: prev.id.clone(),
              domain: prev.domain.clone(),
              token: prev.token.clone(),
              authzStatus: prev.authzStatus.clone(),
              orderStatus: "valid",
              certPem: certPem.clone(),
            });
            s.issuedCerts = s.issuedCerts + 1;
          }
        });
        return jsonRes(
          200,
          JSON.stringify({
            status: "valid",
            authorizations: [base + "/authz/" + id],
            finalize: base + "/finalize/" + id,
            certificate: base + "/cert/" + id,
          }),
        );
      }

      if (path.startsWith("/cert/")) {
        const id = path.slice("/cert/".length as i64);
        const pem = st.lock.update((s): string => {
          const o = s.orders.get(id);
          return o !== undefined ? o.certPem.clone() : "";
        });
        if (pem.length === 0) return jsonRes(404, '{"detail":"not found"}');
        let res = new Response(pem, { status: 200 });
        res.headers.set("content-type", "application/pem-certificate-chain");
        res.headers.set("replay-nonce", nextNonce());
        return res;
      }

      return jsonRes(404, '{"detail":"unknown endpoint"}');
    },
  );

  baseHolder.url.update((u) => {
    u.value = "http://127.0.0.1:" + String(server.port);
  });
  return server;
}

async function main(): Promise<void> throws
  Error | TypeError | IoError | AbortError | AcmeError {
  // 1. Terms of service enforcement & Let's Encrypt defaults.
  let refusedDefault = false;
  try {
    validateAcmeOptions({ domains: ["example.com"] });
  } catch (e) {
    refusedDefault = e instanceof TypeError;
  }
  assert(
    refusedDefault,
    "default Let's Encrypt must refuse omitted termsOfServiceAgreed",
  );

  let refusedFalse = false;
  try {
    new AcmeClient({
      domains: ["example.com"],
      directory: "letsencrypt",
      termsOfServiceAgreed: false,
    });
  } catch (e) {
    refusedFalse = e instanceof TypeError;
  }
  assert(refusedFalse, "letsencrypt must refuse termsOfServiceAgreed: false");

  let refusedStaging = false;
  try {
    validateAcmeOptions({
      domains: ["example.com"],
      directory: "letsencrypt-staging",
    });
  } catch (e) {
    refusedStaging = e instanceof TypeError;
  }
  assert(
    refusedStaging,
    "letsencrypt-staging must refuse omitted termsOfServiceAgreed",
  );

  const stagingClient = new AcmeClient({
    domains: ["example.com"],
    directory: "letsencrypt-staging",
    termsOfServiceAgreed: true,
  });
  assert(
    stagingClient.directoryUrl === LETS_ENCRYPT_STAGING_DIRECTORY,
    "letsencrypt-staging resolves to staging directory",
  );
  const prodClient = new AcmeClient({
    domains: ["example.com"],
    termsOfServiceAgreed: true,
  });
  assert(
    prodClient.directoryUrl === LETS_ENCRYPT_DIRECTORY,
    "omitted directory resolves to Let's Encrypt production",
  );
  print("tos: ok");

  // 2. TLS-ALPN-01 digest, validation certificate, and PKCS#10 CSR generation.
  assert(ACME_TLS_ALPN_PROTOCOL === "acme-tls/1", "ALPN protocol constant");
  assert(ACME_IDENTIFIER_OID === "1.3.6.1.5.5.7.1.31", "acmeIdentifier OID");
  const testPair = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const testPrivPem = testPair.privateKey.export({ format: "pem" });
  const tp = computeJwkThumbprint(testPrivPem);
  assert(tp.length === 43, "SHA-256 base64url thumbprint is 43 chars");

  const sampleToken = "alpn_token-0123456789";
  const digest = computeTlsAlpn01Digest(sampleToken, tp);
  const expectedDigest = sha256(sampleToken + "." + tp);
  assert(digest.length === 32, "TLS-ALPN-01 digest is 32 bytes");
  assert(
    digest.toHex() === expectedDigest.toHex(),
    "TLS-ALPN-01 digest matches SHA-256(token.thumbprint)",
  );

  const alpnCert = buildTlsAlpn01CertPem("alpn.example.com", sampleToken, tp);
  const parsedAlpn = new X509Certificate(alpnCert.certPem);
  assert(
    parsedAlpn.subject.includes("CN=alpn.example.com"),
    "TLS-ALPN-01 cert has expected CN",
  );
  assert(
    (parsedAlpn.subjectAltName ?? "").includes("DNS:alpn.example.com"),
    "TLS-ALPN-01 cert has DNS SAN",
  );
  const alpnExp = parseCertExpiryMs(alpnCert.certPem);
  assert(alpnExp > Date.now(), "TLS-ALPN-01 cert has future expiry");

  const csrDer = buildCsrDer(
    ["app.example.com", "api.example.com"],
    testPrivPem,
  );
  assert(
    csrDer.length > 100 && csrDer[0] === (0x30 as u8),
    "CSR is DER SEQUENCE",
  );
  print("alpn_csr: ok");

  // 3. Full HTTP-01 issuance + badNonce retry + FileAcmeStore persistence & 0600 perms.
  const pebbleState = shared({
    lock: new Lock<MockState>({
      nonceSeq: 0,
      validNonces: new Set<string>(),
      injectBadNonce: true,
      badNonceSent: 0,
      failNextOrder: false,
      accountThumbprint: "",
      orderSeq: 0,
      orders: new Map<string, MockOrder>(),
      httpChallengePort: 0,
      http01Verified: 0,
      certValidSeconds: 90 * 86400,
      issuedCerts: 0,
    }),
  });
  const pebble = await startMockPebble(pebbleState.clone());
  const dirUrl = "http://127.0.0.1:" + String(pebble.port) + "/directory";

  const tempDir = mkdtempSync(join(tmpdir(), "fish-acme-test-"));
  try {
    const stop1 = new AbortController();
    const mgr1 = new AcmeManager({
      domains: ["svc.example.com"],
      email: "ops@example.com",
      directory: dirUrl.clone(),
      termsOfServiceAgreed: true,
      storageDir: tempDir.clone(),
      pollIntervalMs: 10,
      maxPollAttempts: 10,
    });
    const chPort = await mgr1.startHttpChallengeServer(
      "127.0.0.1",
      0,
      stop1.signal.clone(),
    );
    pebbleState.lock.update((s) => {
      s.httpChallengePort = chPort;
    });

    const cert1 = await mgr1.ensureCertificate(stop1.signal.clone());
    assert(cert1.certPem.includes("BEGIN CERTIFICATE"), "issued cert PEM");
    assert(cert1.expiresAt > Date.now(), "issued cert has future expiresAt");
    const after1 = pebbleState.lock.update((s) => ({
      badNonce: s.badNonceSent,
      verified: s.http01Verified,
      issued: s.issuedCerts,
    }));
    assert(after1.badNonce === 1, "badNonce retry was exercised");
    assert(
      after1.verified === 1,
      "HTTP-01 challenge was verified by mock Pebble",
    );
    assert(after1.issued === 1, "one certificate was issued");

    // Verify 0600 permissions on persisted private key files.
    const files = readdirSync(tempDir);
    let keyFiles: i64 = 0;
    for (const f of files) {
      if (f.endsWith(".key.pem")) {
        keyFiles++;
        const st = statSync(join(tempDir, f));
        assert(
          (st.mode & 0o777) === 0o600,
          "private key file must have 0600 permissions",
        );
      }
    }
    assert(keyFiles >= 2, "account and cert private keys persisted with 0600");

    // Second manager reading the same FileAcmeStore must reuse cached cert.
    const mgr2 = new AcmeManager({
      domains: ["svc.example.com"],
      email: "ops@example.com",
      directory: dirUrl.clone(),
      termsOfServiceAgreed: true,
      store: new FileAcmeStore(tempDir.clone()),
      pollIntervalMs: 10,
    });
    const cert2 = await mgr2.ensureCertificate();
    assert(cert2.certPem === cert1.certPem, "FileAcmeStore reused cached cert");
    assert(
      pebbleState.lock.update((s) => s.issuedCerts) === 1,
      "no extra issuance when cached cert is valid",
    );

    mgr2.stop();
    stop1.abort();
    mgr1.stop();
    print("http01_file_store: ok");

    // 4. Shared MemoryAcmeStore across two instances.
    const memStore = new MemoryAcmeStore();
    const stopMem = new AbortController();
    const memMgr1 = new AcmeManager({
      domains: ["mem.example.com"],
      email: "ops@example.com",
      directory: dirUrl.clone(),
      termsOfServiceAgreed: true,
      store: memStore.clone(),
      pollIntervalMs: 10,
    });
    const memChPort = await memMgr1.startHttpChallengeServer(
      "127.0.0.1",
      0,
      stopMem.signal.clone(),
    );
    pebbleState.lock.update((s) => {
      s.httpChallengePort = memChPort;
    });
    const mCert1 = await memMgr1.ensureCertificate(stopMem.signal.clone());
    const memMgr2 = new AcmeManager({
      domains: ["mem.example.com"],
      email: "ops@example.com",
      directory: dirUrl.clone(),
      termsOfServiceAgreed: true,
      store: memStore.clone(),
      pollIntervalMs: 10,
    });
    const mCert2 = await memMgr2.ensureCertificate();
    assert(mCert2.certPem === mCert1.certPem, "MemoryAcmeStore shared cert");
    assert(
      pebbleState.lock.update((s) => s.issuedCerts) === 2,
      "second copy reused shared MemoryAcmeStore cert",
    );
    memMgr2.stop();
    stopMem.abort();
    memMgr1.stop();
    await sleep(50);
    print("memory_store: ok");

    // 5. serve({ tls: { acme: ... } }) + background renewal via reloadTls + health checks.
    let dedicatedChPort: i64 = 0;
    {
      const chProbe = await TcpListener.bind("127.0.0.1", 0);
      dedicatedChPort = chProbe.port;
    }

    pebbleState.lock.update((s) => {
      s.httpChallengePort = dedicatedChPort;
      s.certValidSeconds = 3600;
      s.failNextOrder = false;
    });

    let app = new Router();
    app.get("/ping", async (_req) => new Response("pong", { status: 200 }));
    health(app, [acmeHealthCheck()]);

    const server = await serve(
      {
        hostname: "127.0.0.1",
        port: 0,
        tls: {
          acme: {
            domains: ["localhost"],
            email: "ops@example.com",
            directory: dirUrl.clone(),
            termsOfServiceAgreed: true,
            httpChallengeHost: "127.0.0.1",
            httpChallengePort: dedicatedChPort,
            // Force immediate renewal eligibility (cert valid 1h, renewBeforeMs 2h).
            renewBeforeMs: 7200 * 1000,
            checkIntervalMs: 80,
            retryBaseMs: 30,
            retryMaxMs: 60,
            pollIntervalMs: 10,
          },
        },
      },
      app.handler(),
    );

    const initSt = server.acmeStatus()!;
    assert(initSt.ok, "initial ACME status is ok");
    assert(initSt.renewals >= 1, "initial issuance recorded");
    const globalSt = acmeStatus();
    assert(globalSt !== null && globalSt.ok, "global acmeStatus is ok");

    // Check /ping and /readyz over HTTPS (insecure because mock Pebble uses self-signed leaf).
    const pingRes = await fetch(
      "https://127.0.0.1:" + String(server.port) + "/ping",
      { tls: { insecure: true } },
    );
    const pingBody = await pingRes.text();
    assert(pingRes.status === 200 && pingBody === "pong", "HTTPS ping works");

    const readyOk = await fetch(
      "https://127.0.0.1:" + String(server.port) + "/readyz",
      { tls: { insecure: true } },
    );
    const readyOkBody = await readyOk.text();
    assert(
      readyOk.status === 200 && readyOkBody.includes('"acme":"ok"'),
      "readyz reports acme ok: " + readyOkBody,
    );

    // Induce CA outage -> background renewal fails -> health check reports failure (503).
    pebbleState.lock.update((s) => {
      s.failNextOrder = true;
    });
    let sawFailure = false;
    for (let i: i64 = 0; i < 40; i++) {
      await sleep(25);
      const st = server.acmeStatus()!;
      if (!st.ok && st.failures >= 1 && st.lastError !== null) {
        sawFailure = true;
        break;
      }
    }
    assert(sawFailure, "renewal failure surfaced in acmeStatus");

    const readyFail = await fetch(
      "https://127.0.0.1:" + String(server.port) + "/readyz",
      { tls: { insecure: true } },
    );
    const readyFailBody = await readyFail.text();
    assert(
      readyFail.status === 503 && readyFailBody.includes('"acme":"failed"'),
      "readyz reports acme failed during outage: " + readyFailBody,
    );

    // Restore CA -> retry succeeds -> reloadTls swaps cert -> health check recovers (200).
    const renewalsBefore = server.acmeStatus()!.renewals;
    pebbleState.lock.update((s) => {
      s.failNextOrder = false;
      s.certValidSeconds = 90 * 86400;
    });
    let sawRecovery = false;
    for (let i: i64 = 0; i < 40; i++) {
      await sleep(25);
      const st = server.acmeStatus()!;
      if (st.ok && st.renewals > renewalsBefore && st.lastError === null) {
        sawRecovery = true;
        break;
      }
    }
    assert(sawRecovery, "renewal retry succeeded and reloaded TLS cert");

    const readyRecovered = await fetch(
      "https://127.0.0.1:" + String(server.port) + "/readyz",
      { tls: { insecure: true } },
    );
    assert(readyRecovered.status === 200, "readyz recovered after renewal");

    server.stop();
    await server.finished;
    print("renewal_health: ok");
  } finally {
    try {
      rmSync(tempDir, { recursive: true, force: true });
    } catch (_e) {}
    pebble.stop();
  }
  await pebble.finished;
}

await main();
