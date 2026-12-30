// Unit tests for node:tls helpers (getCiphers, rootCertificates, checkServerIdentity,
// createSecureContext) and X509Certificate parsed through OpenSSL.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { findOpenSsl, HOST_TARGET } from "../../src/target.fsh";
import { removed, root, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string, args: string[] = []): string {
  const dir = scratch(`fish-tls-x509-${name}-`);
  const file = join(dir, "main.fsh");
  const bin = join(dir, "prog");
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  try {
    build(cachedSession(), file, bin);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) {
      assert(false, `compile error:\n${formatError(e, file, src)}`);
    }
    assert(false, `build failed: ${e.message}`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", bin, ...args]);
  const out = text(ran.stdout);
  const err = text(ran.stderr);
  removed(dir);
  assert(
    ran.status === 0,
    `${name} exited with ${ran.status ?? -1}\nstdout:\n${out}\nstderr:\n${err}`,
  );
  same(err, "", `${name} stderr (including FISH_LEAKS=1 check)`);
  return out;
}

test("node:tls module registration exposes X509Certificate and helpers", () => {
  const src = STD_MODULES["tls"];
  assert(src !== undefined, "STD_MODULES entry for tls");
  same(stdModule("node:tls") ?? "", "tls", "node:tls specifier");
  same(stdModule("std:tls") ?? "", "tls", "std:tls specifier");
  same(stdModule("tls") ?? "", "tls", "bare tls specifier");
  for (const name of [
    "X509Certificate",
    "checkServerIdentity",
    "getCiphers",
    "rootCertificates",
    "createSecureContext",
    "SecureContext",
  ]) {
    assert(src!.includes(name), `std:tls should define ${name}`);
  }
});

test(
  "X509Certificate parses PEM and DER certs, checks host/IP/email/issuer/signature, and rejects bad input",
  () => {
    const ssl = findOpenSsl(HOST_TARGET);
    if ("missing" in ssl) skip(ssl.missing);

    const tmp = scratch("fish-x509-gen-");
    const emailCertPath = join(tmp, "email.pem");
    const emailKeyPath = join(tmp, "email-key.pem");
    const gen = spawnSync("openssl", [
      "req",
      "-x509",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-keyout",
      emailKeyPath,
      "-out",
      emailCertPath,
      "-days",
      "30",
      "-nodes",
      "-subj",
      "/CN=wild.example.com",
      "-addext",
      "subjectAltName=DNS:*.example.com,email:alice@example.com,IP:10.20.30.40",
      "-addext",
      "basicConstraints=critical,CA:FALSE",
    ]);
    assert(
      gen.status === 0,
      `openssl req failed: ${text(gen.stderr)}`,
    );

    // Cert with partial wildcard DNS SAN and comma-containing URI SAN (injection test)
    const evilCertPath = join(tmp, "evil.pem");
    const evilKeyPath = join(tmp, "evil-key.pem");
    const evilConfPath = join(tmp, "evil.cnf");
    try {
      writeFileSync(
        evilConfPath,
        "[req]\ndistinguished_name = dn\nx509_extensions = ext\nprompt = no\n" +
          "[dn]\nCN = evil.example.com\n" +
          "[ext]\nbasicConstraints = critical,CA:FALSE\nsubjectAltName = @san\n" +
          "[san]\nDNS.0 = f*.example.com\nURI.0 = https://attacker.test/x, DNS:victim.com\n",
      );
    } catch (e) {
      assert(false, `can't write ${evilConfPath}: ${e.message}`);
    }
    const genEvil = spawnSync("openssl", [
      "req",
      "-x509",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-keyout",
      evilKeyPath,
      "-out",
      evilCertPath,
      "-days",
      "30",
      "-nodes",
      "-config",
      evilConfPath,
    ]);
    assert(
      genEvil.status === 0,
      `openssl req evil failed: ${text(genEvil.stderr)}`,
    );

    const fixtures = join(root(), "tests", "fixtures", "tls");
    const prog = `import { readFileSync } from "node:fs";
import { checkServerIdentity, X509Certificate } from "node:tls";

function main(): void throws IoError | Error {
  const caPem = readFileSync(process.argv[2], "utf8");
  const srvPem = readFileSync(process.argv[3], "utf8");
  const emailPem = readFileSync(process.argv[4], "utf8");
  const evilPem = readFileSync(process.argv[5], "utf8");

  const ca = new X509Certificate(caPem);
  const srv = new X509Certificate(srvPem);
  const emailCert = new X509Certificate(emailPem);
  const evilCert = new X509Certificate(evilPem);

  // Subject, issuer, SAN, validity, serial, CA flag
  assert(srv.subject === "CN=localhost", "subject: " + srv.subject);
  assert(
    srv.issuer === "CN=Fish test CA (test fixture only)",
    "issuer: " + srv.issuer,
  );
  const san = srv.subjectAltName ?? "";
  assert(san.includes("DNS:localhost"), "SAN DNS: " + san);
  assert(san.includes("IP Address:127.0.0.1"), "SAN IPv4: " + san);
  assert(srv.validFrom.includes("GMT"), "validFrom: " + srv.validFrom);
  assert(srv.validTo.includes("GMT"), "validTo: " + srv.validTo);
  assert(
    srv.serialNumber === "1F7747F10A9FF4E8893B8FD346CE61EA707113D1",
    "serialNumber: " + srv.serialNumber,
  );
  assert(!srv.ca, "server cert is not CA");
  assert(ca.ca, "CA cert has ca=true");

  // Fingerprints: SHA-1 (59 chars), SHA-256 (95 chars), SHA-512 (191 chars)
  assert(srv.fingerprint.length === 59, "sha1 len: " + String(srv.fingerprint.length));
  assert(srv.fingerprint256.length === 95, "sha256 len: " + String(srv.fingerprint256.length));
  assert(srv.fingerprint512.length === 191, "sha512 len: " + String(srv.fingerprint512.length));
  assert(srv.fingerprint.includes(":"), "sha1 colon-hex");
  assert(srv.fingerprint256.includes(":"), "sha256 colon-hex");
  assert(srv.fingerprint512.includes(":"), "sha512 colon-hex");

  // PEM toString() and DER raw round-trip
  const pemOut = srv.toString();
  assert(
    pemOut.startsWith("-----BEGIN CERTIFICATE-----"),
    "toString starts with BEGIN CERTIFICATE",
  );
  assert(
    pemOut.includes("-----END CERTIFICATE-----"),
    "toString ends with END CERTIFICATE",
  );
  assert(srv.raw.length > 100, "raw DER non-empty");
  const fromDer = new X509Certificate(srv.raw.clone());
  assert(fromDer.subject === srv.subject, "DER subject matches");
  assert(fromDer.issuer === srv.issuer, "DER issuer matches");
  assert(fromDer.fingerprint256 === srv.fingerprint256, "DER fingerprint256 matches");
  assert(fromDer.serialNumber === srv.serialNumber, "DER serialNumber matches");

  // checkHost, checkIP, checkEmail
  assert(srv.checkHost("localhost") === "localhost", "checkHost localhost");
  assert(srv.checkHost("nope.example.com") === undefined, "checkHost mismatch");
  assert(srv.checkIP("127.0.0.1") === "127.0.0.1", "checkIP 127.0.0.1");
  assert(srv.checkIP("::1") === "::1", "checkIP ::1");
  assert(srv.checkIP("10.0.0.1") === undefined, "checkIP mismatch");

  assert(
    emailCert.checkHost("sub.example.com") === "*.example.com",
    "checkHost wildcard",
  );
  assert(
    emailCert.checkHost("a.b.example.com") === undefined,
    "checkHost rejects multi-label",
  );
  assert(
    emailCert.checkEmail("alice@example.com") === "alice@example.com",
    "checkEmail match",
  );
  assert(
    emailCert.checkEmail("bob@example.com") === undefined,
    "checkEmail mismatch",
  );
  assert(
    emailCert.checkIP("10.20.30.40") === "10.20.30.40",
    "checkIP generated",
  );

  // checkIssued and verify
  assert(srv.checkIssued(ca), "server issued by ca");
  assert(ca.checkIssued(ca), "ca self-issued");
  assert(!ca.checkIssued(srv), "ca not issued by server");
  assert(srv.verify(ca.publicKey), "server verified by ca public key");
  assert(!srv.verify(srv.publicKey), "server not verified by own public key");
  assert(ca.verify(ca.publicKey), "ca self-verified");

  // Security regressions: partial-label wildcard rejected by checkHost, embedded NUL rejected by
  // checkIP/checkHost/checkEmail, and comma-bearing URI SAN cannot inject a forged DNS SAN
  assert(
    evilCert.checkHost("foo.example.com") === undefined,
    "checkHost rejects partial-label wildcard f*.example.com",
  );
  assert(
    checkServerIdentity("victim.com", evilCert) !== undefined,
    "URI SAN containing ', DNS:victim.com' must not match victim.com",
  );
  assert(
    srv.checkIP("127.0.0.1\\x00.evil") === undefined,
    "checkIP rejects embedded NUL",
  );
  assert(
    srv.checkHost("localhost\\x00.evil") === undefined,
    "checkHost rejects embedded NUL",
  );

  // Invalid PEM and DER are rejected cleanly
  let badPemRejected = false;
  try {
    const _bad = new X509Certificate("not a certificate");
  } catch (e) {
    badPemRejected = e.message.includes("ERR_CRYPTO_INVALID_X509");
  }
  assert(badPemRejected, "invalid PEM should throw");

  let badDerRejected = false;
  try {
    const _bad2 = new X509Certificate([0x30 as u8, 0x01 as u8, 0xff as u8]);
  } catch (e) {
    badDerRejected = e.message.includes("ERR_CRYPTO_INVALID_X509");
  }
  assert(badDerRejected, "invalid DER should throw");

  let emptyRejected = false;
  try {
    const _bad3 = new X509Certificate("");
  } catch (e) {
    emptyRejected = e.message.includes("ERR_CRYPTO_INVALID_X509");
  }
  assert(emptyRejected, "empty input should throw");

  console.log("OK");
}
`;

    const out = runProgram("x509", prog, [
      join(fixtures, "ca.pem"),
      join(fixtures, "server.pem"),
      emailCertPath,
      evilCertPath,
    ]);
    removed(tmp);
    same(out, "OK\n", "x509 program output");
  },
  { timeout: 120_000 },
);

test(
  "checkServerIdentity enforces RFC 6125 DNS wildcards, IP SANs, and CN fallback",
  () => {
    const ssl = findOpenSsl(HOST_TARGET);
    if ("missing" in ssl) skip(ssl.missing);

    const fixtures = join(root(), "tests", "fixtures", "tls");
    const prog = `import { readFileSync } from "node:fs";
import { checkServerIdentity, type PeerCertificate, X509Certificate } from "node:tls";

function makePeer(subject: string, subjectAltName?: string): PeerCertificate {
  return {
    subject,
    issuer: "CN=Test CA",
    validFrom: "Jan  1 00:00:00 2026 GMT",
    validTo: "Jan  1 00:00:00 2036 GMT",
    fingerprint256: "AA:BB",
    subjectAltName,
  };
}

function main(): void throws IoError | Error {
  // Real X509Certificate from fixture
  const srv = new X509Certificate(readFileSync(process.argv[2], "utf8"));
  assert(checkServerIdentity("localhost", srv) === undefined, "exact DNS match on X509Certificate");
  assert(checkServerIdentity("LOCALHOST", srv) === undefined, "case-insensitive DNS match");
  assert(checkServerIdentity("127.0.0.1", srv) === undefined, "IPv4 SAN match");
  assert(checkServerIdentity("::1", srv) === undefined, "IPv6 SAN canonical match");
  assert(checkServerIdentity("10.0.0.1", srv) !== undefined, "IPv4 SAN mismatch");
  assert(checkServerIdentity("other.local", srv) !== undefined, "DNS mismatch");

  // Wildcard *.example.com
  const wild = makePeer("CN=other.com", "DNS:*.example.com");
  assert(checkServerIdentity("api.example.com", wild) === undefined, "wildcard single label match");
  assert(checkServerIdentity("API.Example.COM", wild) === undefined, "wildcard case-insensitive");
  assert(checkServerIdentity("a.b.example.com", wild) !== undefined, "reject multi-label wildcard");
  assert(checkServerIdentity("example.com", wild) !== undefined, "reject bare domain for wildcard");

  // Partial-label wildcard f*.example.com must be rejected
  const partial = makePeer("CN=foo.example.com", "DNS:f*.example.com");
  assert(checkServerIdentity("foo.example.com", partial) !== undefined, "reject partial-label wildcard");

  // TLD wildcard *.com must be rejected
  const tldWild = makePeer("CN=x", "DNS:*.com");
  assert(checkServerIdentity("example.com", tldWild) !== undefined, "reject TLD wildcard");

  // CN fallback when no SANs exist
  const cnOnly = makePeer("O=Test Org\\nCN=cn.example.com");
  assert(checkServerIdentity("cn.example.com", cnOnly) === undefined, "CN fallback exact match");
  assert(checkServerIdentity("wrong.example.com", cnOnly) !== undefined, "CN fallback mismatch");
  assert(checkServerIdentity("127.0.0.1", makePeer("CN=127.0.0.1")) !== undefined, "IP never matches CN");

  // Single-RDN CN with slash must not be split on "/"
  const slashCn = makePeer("CN=victim.com/attacker");
  assert(
    checkServerIdentity("victim.com", slashCn) !== undefined,
    "single-RDN CN=victim.com/attacker must not match victim.com",
  );
  // OpenSSL one-line format starting with "/" is split properly
  const opensslOneLine = makePeer("/O=Test/CN=oneline.example.com");
  assert(
    checkServerIdentity("oneline.example.com", opensslOneLine) === undefined,
    "OpenSSL one-line /O=.../CN=... matches",
  );

  // Empty DNS labels must be rejected
  const emptyLabel = makePeer("CN=x", "DNS:*..com");
  assert(
    checkServerIdentity("a..com", emptyLabel) !== undefined,
    "reject empty label wildcard *..com",
  );

  // Quoted URI SAN containing ", DNS:victim.com" must not inject a DNS SAN
  const quotedSan = makePeer("CN=x", 'URI:"https://a, DNS:victim.com"');
  assert(
    checkServerIdentity("victim.com", quotedSan) !== undefined,
    "quoted URI SAN must not inject DNS:victim.com",
  );

  // CN ignored when SANs exist
  const sanOverridesCn = makePeer("CN=ignored.example.com", "DNS:actual.example.com");
  assert(checkServerIdentity("actual.example.com", sanOverridesCn) === undefined, "SAN match");
  assert(
    checkServerIdentity("ignored.example.com", sanOverridesCn) !== undefined,
    "CN must be ignored when SANs exist",
  );

  // IP SAN match and mismatch on PeerCertificate
  const ipPeer = makePeer("CN=host", "IP Address:192.0.2.10, IP Address:2001:db8::1");
  assert(checkServerIdentity("192.0.2.10", ipPeer) === undefined, "IPv4 peer match");
  assert(checkServerIdentity("192.0.2.11", ipPeer) !== undefined, "IPv4 peer mismatch");
  assert(checkServerIdentity("2001:0db8:0000:0000:0000:0000:0000:0001", ipPeer) === undefined, "IPv6 expanded match");

  console.log("OK");
}
`;

    const out = runProgram("identity", prog, [join(fixtures, "server.pem")]);
    same(out, "OK\n", "checkServerIdentity program output");
  },
  { timeout: 120_000 },
);

test(
  "getCiphers, rootCertificates, and createSecureContext work end-to-end with zero leaks",
  () => {
    const ssl = findOpenSsl(HOST_TARGET);
    if ("missing" in ssl) skip(ssl.missing);

    const fixtures = join(root(), "tests", "fixtures", "tls");
    const prog = `import { readFileSync } from "node:fs";
import {
  createSecureContext,
  getCiphers,
  rootCertificates,
  SecureContext,
  X509Certificate,
} from "node:tls";

function main(): void throws IoError | Error {
  // getCiphers returns non-empty lowercase OpenSSL TLS cipher suite names
  const ciphers = getCiphers();
  assert(ciphers.length > 0, "getCiphers non-empty");
  let sawTls13 = false;
  for (const c of ciphers) {
    assert(c === c.toLowerCase(), "cipher is lowercase: " + c);
    if (c === "tls_aes_256_gcm_sha384" || c === "tls_aes_128_gcm_sha256") {
      sawTls13 = true;
    }
  }
  assert(sawTls13, "getCiphers includes TLS 1.3 cipher");

  // rootCertificates contains valid PEM certificates
  assert(rootCertificates.length > 0, "rootCertificates non-empty");
  assert(
    rootCertificates[0].startsWith("-----BEGIN CERTIFICATE-----"),
    "rootCertificates[0] is PEM",
  );
  const firstRoot = new X509Certificate(rootCertificates[0]);
  assert(firstRoot.subject.length > 0, "parsed first root cert has subject");

  // createSecureContext with defaults and valid options
  const emptyCtx = createSecureContext();
  assert(emptyCtx instanceof SecureContext, "default createSecureContext");

  const caPem = readFileSync(process.argv[2], "utf8");
  const srvPem = readFileSync(process.argv[3], "utf8");
  const srvKey = readFileSync(process.argv[4], "utf8");
  const clientKey = readFileSync(process.argv[5], "utf8");

  const ctx = createSecureContext({
    ca: caPem,
    cert: srvPem,
    key: srvKey,
    minVersion: "TLSv1.2",
    maxVersion: "TLSv1.3",
    ciphers: "DEFAULT",
    alpnProtocols: ["h2", "http/1.1"],
  });
  assert(ctx.minVersion === "TLSv1.2", "minVersion preserved");
  assert(ctx.maxVersion === "TLSv1.3", "maxVersion preserved");
  assert(ctx.ciphers === "DEFAULT", "ciphers preserved");
  assert(
    ctx.alpnProtocols !== undefined && ctx.alpnProtocols!.length === 2,
    "alpnProtocols preserved",
  );

  // Rejects mismatched key and cert
  let mismatchRejected = false;
  try {
    const _m = createSecureContext({ cert: srvPem, key: clientKey });
  } catch (e) {
    mismatchRejected = e.message.includes("does not match");
  }
  assert(mismatchRejected, "mismatched cert/key should throw");

  // Rejects invalid version range
  let verRejected = false;
  try {
    const _v = createSecureContext({ minVersion: "TLSv1.3", maxVersion: "TLSv1.2" });
  } catch (e) {
    verRejected = e.message.includes("ERR_TLS_INVALID_PROTOCOL_VERSION");
  }
  assert(verRejected, "minVersion > maxVersion should throw");

  // Rejects invalid version name
  let badVerRejected = false;
  try {
    const _bv = createSecureContext({ minVersion: "SSLv3" });
  } catch (e) {
    badVerRejected = e.message.includes("ERR_TLS_INVALID_PROTOCOL_VERSION");
  }
  assert(badVerRejected, "invalid minVersion should throw");

  // Rejects invalid certificate
  let badCertRejected = false;
  try {
    const _bc = createSecureContext({ cert: "not a cert" });
  } catch (e) {
    badCertRejected = e.message.includes("ERR_TLS_INVALID_CONTEXT");
  }
  assert(badCertRejected, "invalid cert should throw");

  console.log("OK");
}
`;

    const out = runProgram("helpers", prog, [
      join(fixtures, "ca.pem"),
      join(fixtures, "server.pem"),
      join(fixtures, "server-key.pem"),
      join(fixtures, "client-key.pem"),
    ]);
    same(out, "OK\n", "helpers program output");
  },
  { timeout: 120_000 },
);
