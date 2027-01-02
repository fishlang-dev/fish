// End-to-end unit tests for pure-Fish TLS 1.3 (RFC 8446):
// - X.509 DER parser, strict bounds checks, chain/validity/SAN hostname verification
// - Full client <-> server TLS 1.3 handshake over loopback TCP and in-memory duplex transport
// - ChaCha20-Poly1305 (preferred) and AES-128-GCM cipher suites
// - Ed25519 and ECDSA P-256 certificates & CertificateVerify
// - ALPN negotiation, KeyUpdate, close_notify, tampered record MAC rejection
// - NewSessionTicket + PSK session resumption

import {
  buildX509Certificate,
  createMemoryTransportPair,
  matchHostname,
  parseX509Certificate,
  TcpTlsTransport,
  TLS_AES_128_GCM_SHA256,
  TLS_CHACHA20_POLY1305_SHA256,
  tls13ClientHandshake,
  tls13Connect,
  tls13ServerHandshake,
  Tls13SessionStore,
  TlsError,
  verifyX509Chain,
  type Tls13PrivateKey,
  type Tls13SessionTicket,
} from "../../src/std/modules/tls13.fsh";
import { same } from "./support.fsh";

function utf8(s: string): u8[] {
  return new TextEncoder().encode(s);
}

function fromUtf8(b: Ref<u8[]>): string {
  return new TextDecoder().decode(b);
}

function makeSeed(fill: u8): u8[] {
  let out: u8[] = new Array(32).fill(fill);
  out[0] = (fill ^ (0x5a as u8)) as u8;
  out[31] = (fill ^ (0xa5 as u8)) as u8;
  return out;
}

const FIXED_NOW_MS: i64 = 1798761600000; // 2027-01-01T00:00:00Z
const NOT_BEFORE_MS: i64 = FIXED_NOW_MS - 86400000 * 30;
const NOT_AFTER_MS: i64 = FIXED_NOW_MS + 86400000 * 365;

type TestPki = {
  caKey: Tls13PrivateKey;
  caDer: u8[];
  leafKey: Tls13PrivateKey;
  leafDer: u8[];
};

function makeEd25519Pki(
  dnsNames: string[] = ["localhost", "*.example.test"],
  ipv4Addresses: string[] = ["127.0.0.1"],
  notBeforeMs: i64 = NOT_BEFORE_MS,
  notAfterMs: i64 = NOT_AFTER_MS,
): TestPki {
  const caKey: Tls13PrivateKey = { kind: "ed25519", seed: makeSeed(0x11 as u8) };
  const leafKey: Tls13PrivateKey = { kind: "ed25519", seed: makeSeed(0x22 as u8) };
  const caDer = buildX509Certificate({
    subjectCn: "Fish Test Root CA",
    subjectKey: caKey.clone(),
    isCa: true,
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x01 as u8],
  });
  const leafDer = buildX509Certificate({
    subjectCn: "localhost",
    issuerCn: "Fish Test Root CA",
    subjectKey: leafKey.clone(),
    issuerKey: caKey.clone(),
    dnsNames,
    ipv4Addresses,
    isCa: false,
    notBeforeMs,
    notAfterMs,
    serialBytes: [0x02 as u8],
  });
  return { caKey, caDer, leafKey, leafDer };
}

function makeP256Pki(): TestPki {
  const caKey: Tls13PrivateKey = { kind: "p256", privateKey: makeSeed(0x33 as u8) };
  const leafKey: Tls13PrivateKey = { kind: "p256", privateKey: makeSeed(0x44 as u8) };
  const caDer = buildX509Certificate({
    subjectCn: "Fish P256 Root CA",
    subjectKey: caKey.clone(),
    isCa: true,
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x10 as u8],
  });
  const leafDer = buildX509Certificate({
    subjectCn: "p256.example.test",
    issuerCn: "Fish P256 Root CA",
    subjectKey: leafKey.clone(),
    issuerKey: caKey.clone(),
    dnsNames: ["p256.example.test"],
    isCa: false,
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x11 as u8],
  });
  return { caKey, caDer, leafKey, leafDer };
}

// ============================================================================
// 1. X.509 DER Parser, Strict Bounds Checks, Chain & Hostname Verification
// ============================================================================

test("X.509 DER parsing, strict bounds checks, and hostname matching", () => {
  try {
    const pki = makeEd25519Pki();
    const cert = parseX509Certificate(pki.leafDer);

    assert(cert.version === 3, "v3 certificate");
    same(cert.commonName, "localhost", "leaf CN");
    assert(cert.isCa === false, "leaf is not CA");
    assert(cert.dnsNames.includes("localhost"), "SAN includes localhost");
    assert(cert.dnsNames.includes("*.example.test"), "SAN includes wildcard");
    assert(cert.ipAddresses.includes("127.0.0.1"), "SAN includes 127.0.0.1");

    // Hostname matching rules (RFC 6125)
    assert(matchHostname(cert, "localhost"), "exact DNS match");
    assert(matchHostname(cert, "LOCALHOST"), "case-insensitive DNS match");
    assert(matchHostname(cert, "api.example.test"), "single-label wildcard match");
    assert(!matchHostname(cert, "a.b.example.test"), "wildcard must not match multi-label");
    assert(!matchHostname(cert, "example.test"), "wildcard must not match bare apex");
    assert(matchHostname(cert, "127.0.0.1"), "IPv4 SAN match");
    assert(!matchHostname(cert, "127.0.0.2"), "wrong IPv4 must fail");
    assert(!matchHostname(cert, "evil.test"), "unrelated hostname must fail");

    // Valid chain verification
    const verified = verifyX509Chain(
      [pki.leafDer.clone()],
      [pki.caDer.clone()],
      "api.example.test",
      FIXED_NOW_MS,
    );
    assert(verified.length === 1, "verified chain length");

    // Reject wrong hostname
    let wrongHostFailed = false;
    try {
      verifyX509Chain([pki.leafDer.clone()], [pki.caDer.clone()], "wrong.test", FIXED_NOW_MS);
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "hostname_mismatch", "wrong hostname error code");
        wrongHostFailed = true;
      }
    }
    assert(wrongHostFailed, "wrong hostname must throw TlsError");

    // Reject tampered certificate
    let tampered = pki.leafDer.clone();
    tampered[tampered.length - 5] = (tampered[tampered.length - 5]! ^ (0xff as u8)) as u8;
    let tamperedFailed = false;
    try {
      verifyX509Chain([tampered], [pki.caDer.clone()], "localhost", FIXED_NOW_MS);
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "bad_certificate", "tampered cert error code");
        tamperedFailed = true;
      }
    }
    assert(tamperedFailed, "tampered cert must throw TlsError");

    // Reject expired certificate
    let expiredFailed = false;
    try {
      verifyX509Chain(
        [pki.leafDer.clone()],
        [pki.caDer.clone()],
        "localhost",
        NOT_AFTER_MS + 10000,
      );
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "certificate_expired", "expired cert error code");
        expiredFailed = true;
      }
    }
    assert(expiredFailed, "expired cert must throw TlsError");

    // Reject untrusted CA
    let untrustedFailed = false;
    try {
      verifyX509Chain([pki.leafDer.clone()], [], "localhost", FIXED_NOW_MS);
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "unknown_ca", "untrusted CA error code");
        untrustedFailed = true;
      }
    }
    assert(untrustedFailed, "untrusted CA must throw TlsError");

    // Strict DER bounds checks: truncated, indefinite length, non-canonical length, trailing garbage
    const malformed: u8[][] = [
      [0x30 as u8, 0x80 as u8, 0x00 as u8, 0x00 as u8], // indefinite length
      [0x30 as u8, 0x81 as u8, 0x02 as u8, 0x05 as u8, 0x00 as u8], // non-minimal long length
      [0x30 as u8, 0x10 as u8, 0x02 as u8, 0x01 as u8], // truncated
    ];
    for (let i: usize = 0; i < malformed.length; i++) {
      let failed = false;
      try {
        parseX509Certificate(malformed[i]!);
      } catch (e) {
        if (e instanceof TlsError) failed = true;
      }
      assert(failed, "malformed DER case " + String(i) + " must be rejected");
    }

    let withTrailing = pki.leafDer.clone();
    withTrailing.push(0x00 as u8);
    let trailingFailed = false;
    try {
      parseX509Certificate(withTrailing);
    } catch (e) {
      if (e instanceof TlsError) trailingFailed = true;
    }
    assert(trailingFailed, "DER with trailing bytes must be rejected");
  } catch (e) {
    assert(false, "X.509 test failed: " + e.message);
  }
});

// ============================================================================
// 2. Full TLS 1.3 Client <-> Server over Loopback TCP (ChaCha20-Poly1305 + Multi-Record)
// ============================================================================

test("TLS 1.3 loopback TCP handshake, ChaCha20-Poly1305 preference, and bidirectional multi-record data", async () => {
  try {
    const pki = makeEd25519Pki();
    const listener = await TcpListener.bind("127.0.0.1", 0);
    const port = listener.port;

    // Build a 20 KiB payload to exercise multi-record (> 16 KiB) fragmentation and reassembly.
    let bigPayload: u8[] = new Array(20480).fill(0 as u8);
    for (let i: usize = 0; i < bigPayload.length; i++) {
      bigPayload[i] = ((i * 31 + 7) & 0xff) as u8;
    }
    const bigExpected = bigPayload.clone();

    const serverDone = new Channel<string>(1);
    const serverDoneTx = serverDone.clone();
    const caLeaf = pki.leafDer.clone();
    const srvKey = pki.leafKey.clone();

    spawn(async () => {
      try {
        const accepted = await listener.accept();
        let srvConn = await tls13ServerHandshake(new TcpTlsTransport(accepted), {
          certificateChain: [caLeaf],
          privateKey: srvKey,
          alpnProtocols: ["h2", "http/1.1"],
        });
        try {
          const info = srvConn.sessionInfo();
          assert(
            info.cipherSuite === TLS_CHACHA20_POLY1305_SHA256,
            "server must prefer ChaCha20-Poly1305",
          );
          assert(info.alpnProtocol === "h2", "server must negotiate h2 ALPN");

          // Echo greeting
          const reqOpt = await srvConn.read(4096);
          assert(reqOpt !== null, "server read greeting");
          same(fromUtf8(reqOpt!), "hello pure-fish tls 1.3", "server received greeting");
          await srvConn.write(utf8("ack: " + fromUtf8(reqOpt!)));

          // Echo 20 KiB payload
          let received: u8[] = [];
          while (received.length < 20480) {
            const chunk = await srvConn.read(8192);
            if (chunk === null) break;
            for (let i: usize = 0; i < chunk!.length; i++) received.push(chunk![i]!);
          }
          await srvConn.write(received);

          // Expect clean close_notify EOF
          const eof = await srvConn.read(1024);
          assert(eof === null, "server should observe EOF on client close_notify");
          await serverDoneTx.send("ok");
        } finally {
          await srvConn.close();
        }
      } catch (e) {
        await serverDoneTx.send("err: " + e.message);
      }
    });

    let cliConn = await tls13Connect("127.0.0.1", port, {
      serverName: "localhost",
      trustedRoots: [pki.caDer.clone()],
      alpnProtocols: ["h2", "http/1.1"],
      nowMs: FIXED_NOW_MS,
    });
    try {
      const info = cliConn.sessionInfo();
      same(info.version, "TLSv1.3", "protocol version");
      assert(info.cipherSuite === TLS_CHACHA20_POLY1305_SHA256, "client preferred ChaCha20-Poly1305");
      same(info.alpnProtocol ?? "", "h2", "client negotiated h2");
      assert(info.resumed === false, "full handshake is not resumed");
      assert(info.peerCertificates.length === 1, "peer cert chain populated");

      await cliConn.write(utf8("hello pure-fish tls 1.3"));
      const reply = await cliConn.read(4096);
      assert(reply !== null, "client read reply");
      same(fromUtf8(reply!), "ack: hello pure-fish tls 1.3", "client received echo");

      await cliConn.write(bigPayload);
      let echoed: u8[] = [];
      while (echoed.length < bigExpected.length) {
        const chunk = await cliConn.read(8192);
        if (chunk === null) break;
        for (let i: usize = 0; i < chunk!.length; i++) echoed.push(chunk![i]!);
      }
      assert(echoed.length === bigExpected.length, "20 KiB echoed length");
      for (let i: usize = 0; i < bigExpected.length; i++) {
        if (echoed[i]! !== bigExpected[i]!) {
          assert(false, "byte mismatch at offset " + String(i));
        }
      }
    } finally {
      await cliConn.close();
    }

    const srvStatus = await serverDone.receive();
    same(srvStatus ?? "", "ok", "server task completed cleanly");
  } catch (e) {
    assert(false, "loopback TCP test failed: " + e.message);
  }
});

// ============================================================================
// 3. AES-128-GCM + ECDSA P-256 Certificate + ALPN Fallback
// ============================================================================

test("TLS 1.3 AES-128-GCM with P-256 certificate and ALPN negotiation", async () => {
  try {
    const pki = makeP256Pki();
    const pair = createMemoryTransportPair();
    const srvDone = new Channel<string>(1);
    const srvDoneTx = srvDone.clone();

    const srvTransport = pair.server;
    const leafDer = pki.leafDer.clone();
    const leafKey = pki.leafKey.clone();

    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [leafDer],
          privateKey: leafKey,
          cipherSuites: [TLS_AES_128_GCM_SHA256],
          alpnProtocols: ["http/1.1"],
        });
        try {
          assert(srv.sessionInfo().cipherSuite === TLS_AES_128_GCM_SHA256, "server AES-128-GCM");
          same(srv.sessionInfo().alpnProtocol ?? "", "http/1.1", "server ALPN http/1.1");
          const msg = await srv.read(1024);
          assert(msg !== null, "server read AES-GCM message");
          await srv.write(utf8("p256-aes:" + fromUtf8(msg!)));
          await srvDoneTx.send("ok");
        } finally {
          await srv.close();
        }
      } catch (e) {
        await srvDoneTx.send("err: " + e.message);
      }
    });

    let cli = await tls13ClientHandshake(pair.client, {
      serverName: "p256.example.test",
      trustedRoots: [pki.caDer.clone()],
      alpnProtocols: ["h2", "http/1.1"],
      nowMs: FIXED_NOW_MS,
    });
    try {
      assert(cli.sessionInfo().cipherSuite === TLS_AES_128_GCM_SHA256, "client AES-128-GCM");
      same(cli.sessionInfo().alpnProtocol ?? "", "http/1.1", "client ALPN http/1.1");
      await cli.write(utf8("ping"));
      const resp = await cli.read(1024);
      assert(resp !== null, "client read AES-GCM response");
      same(fromUtf8(resp!), "p256-aes:ping", "AES-GCM roundtrip");
    } finally {
      await cli.close();
    }

    same((await srvDone.receive()) ?? "", "ok", "P-256 AES-GCM server ok");
  } catch (e) {
    assert(false, "AES-GCM P-256 test failed: " + e.message);
  }
});

// ============================================================================
// 4. Handshake Certificate Rejections (Wrong Hostname, Expired, Tampered)
// ============================================================================

test("TLS 1.3 handshake rejects wrong hostname, expired cert, and tampered cert", async () => {
  // 4a. Wrong hostname
  {
    const pki = makeEd25519Pki();
    const pair = createMemoryTransportPair();
    const srvTransport = pair.server;
    const leafDer = pki.leafDer.clone();
    const leafKey = pki.leafKey.clone();
    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [leafDer],
          privateKey: leafKey,
        });
        await srv.close();
      } catch (_e) {
        // Expected failure when client aborts with bad_certificate alert
      }
    });
    let rejected = false;
    try {
      let cli = await tls13ClientHandshake(pair.client, {
        serverName: "not-in-san.test",
        trustedRoots: [pki.caDer.clone()],
        nowMs: FIXED_NOW_MS,
      });
      await cli.close();
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "hostname_mismatch", "handshake hostname mismatch code");
        rejected = true;
      }
    }
    assert(rejected, "handshake must reject wrong hostname");
  }

  // 4b. Expired certificate
  {
    const expiredPki = makeEd25519Pki(
      ["localhost"],
      ["127.0.0.1"],
      NOT_BEFORE_MS - 86400000 * 60,
      FIXED_NOW_MS - 1000,
    );
    const pair = createMemoryTransportPair();
    const srvTransport = pair.server;
    const leafDer = expiredPki.leafDer.clone();
    const leafKey = expiredPki.leafKey.clone();
    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [leafDer],
          privateKey: leafKey,
        });
        await srv.close();
      } catch (_e) {
        // Expected failure
      }
    });
    let rejected = false;
    try {
      let cli = await tls13ClientHandshake(pair.client, {
        serverName: "localhost",
        trustedRoots: [expiredPki.caDer.clone()],
        nowMs: FIXED_NOW_MS,
      });
      await cli.close();
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "certificate_expired", "handshake expired cert code");
        rejected = true;
      }
    }
    assert(rejected, "handshake must reject expired cert");
  }

  // 4c. Tampered certificate
  {
    const pki = makeEd25519Pki();
    let badLeaf = pki.leafDer.clone();
    badLeaf[badLeaf.length - 4] = (badLeaf[badLeaf.length - 4]! ^ (0x01 as u8)) as u8;
    const pair = createMemoryTransportPair();
    const srvTransport = pair.server;
    const leafKey = pki.leafKey.clone();
    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [badLeaf],
          privateKey: leafKey,
        });
        await srv.close();
      } catch (_e) {
        // Expected failure
      }
    });
    let rejected = false;
    try {
      let cli = await tls13ClientHandshake(pair.client, {
        serverName: "localhost",
        trustedRoots: [pki.caDer.clone()],
        nowMs: FIXED_NOW_MS,
      });
      await cli.close();
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "bad_certificate", "handshake tampered cert code");
        rejected = true;
      }
    }
    assert(rejected, "handshake must reject tampered cert");
  }
});

// ============================================================================
// 5. Tampered Record MAC Rejection
// ============================================================================

test("TLS 1.3 rejects tampered encrypted record MAC", async () => {
  try {
    const pki = makeEd25519Pki();
    const tamperArmed = shared<{ armed: Atomic<i64> }>({ armed: new Atomic(0) });
    const tamperFlagForHook = tamperArmed.clone();

    const pair = createMemoryTransportPair(null, (wireBytes: u8[]): u8[] => {
      if (tamperFlagForHook.armed.load() === 1 && wireBytes.length > 10) {
        let mutated = wireBytes.clone();
        mutated[mutated.length - 1] = (mutated[mutated.length - 1]! ^ (0x80 as u8)) as u8;
        return mutated;
      }
      return wireBytes;
    });

    const srvTransport = pair.server;
    const leafDer = pki.leafDer.clone();
    const leafKey = pki.leafKey.clone();
    const tamperFlagForSrv = tamperArmed.clone();
    const srvDone = new Channel<string>(1);
    const srvDoneTx = srvDone.clone();

    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [leafDer],
          privateKey: leafKey,
        });
        try {
          const req = await srv.read(1024);
          assert(req !== null, "server read trigger");
          tamperFlagForSrv.armed.store(1);
          await srv.write(utf8("tampered payload"));
          await srvDoneTx.send("ok");
        } finally {
          await srv.close();
        }
      } catch (e) {
        await srvDoneTx.send("err: " + e.message);
      }
    });

    let cli = await tls13ClientHandshake(pair.client, {
      serverName: "localhost",
      trustedRoots: [pki.caDer.clone()],
      nowMs: FIXED_NOW_MS,
    });
    let badMacCaught = false;
    try {
      await cli.write(utf8("go"));
      await cli.read(1024);
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "bad_record_mac", "tampered record must fail with bad_record_mac");
        badMacCaught = true;
      }
    } finally {
      await cli.close();
    }
    assert(badMacCaught, "tampered record MAC must be rejected");
    await srvDone.receive();
  } catch (e) {
    assert(false, "tampered MAC test failed: " + e.message);
  }
});

// ============================================================================
// 6. KeyUpdate Traffic Key Rotation (RFC 8446 Section 4.6.3)
// ============================================================================

test("TLS 1.3 KeyUpdate rotates both directions cleanly", async () => {
  try {
    const pki = makeEd25519Pki();
    const pair = createMemoryTransportPair();
    const srvTransport = pair.server;
    const leafDer = pki.leafDer.clone();
    const leafKey = pki.leafKey.clone();
    const srvDone = new Channel<string>(1);
    const srvDoneTx = srvDone.clone();

    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [leafDer],
          privateKey: leafKey,
        });
        try {
          const m1 = await srv.read(1024);
          same(fromUtf8(m1!), "before-update", "server msg before key update");
          await srv.write(utf8("srv-before"));

          // Reading m2 transparently processes client's KeyUpdate(request_update=1)
          // and rotates server read + write keys.
          const m2 = await srv.read(1024);
          same(fromUtf8(m2!), "after-update", "server msg after key update");
          await srv.write(utf8("srv-after"));
          await srvDoneTx.send("ok");
        } finally {
          await srv.close();
        }
      } catch (e) {
        await srvDoneTx.send("err: " + e.message);
      }
    });

    let cli = await tls13ClientHandshake(pair.client, {
      serverName: "localhost",
      trustedRoots: [pki.caDer.clone()],
      nowMs: FIXED_NOW_MS,
    });
    try {
      await cli.write(utf8("before-update"));
      const r1 = await cli.read(1024);
      same(fromUtf8(r1!), "srv-before", "client msg before key update");

      await cli.keyUpdate(true);
      await cli.write(utf8("after-update"));
      const r2 = await cli.read(1024);
      same(fromUtf8(r2!), "srv-after", "client msg after key update");
    } finally {
      await cli.close();
    }

    same((await srvDone.receive()) ?? "", "ok", "KeyUpdate server ok");
  } catch (e) {
    assert(false, "KeyUpdate test failed: " + e.message);
  }
});

// ============================================================================
// 7. NewSessionTicket + PSK Session Resumption (RFC 8446 Section 4.6.1 / 2.2)
// ============================================================================

test("TLS 1.3 NewSessionTicket and PSK session resumption", async () => {
  try {
    const pki2 = makeEd25519Pki();
    const listener = await TcpListener.bind("127.0.0.1", 0);
    const port = listener.port;
    const serverResults = new Channel<string>(2);
    const serverResultsTx = serverResults.clone();
    const leafDer2 = pki2.leafDer.clone();
    const leafKey2 = pki2.leafKey.clone();

    spawn(async () => {
      const srvStore = new Tls13SessionStore();
      for (let connIdx: i64 = 0; connIdx < 2; connIdx++) {
        try {
          const sock = await listener.accept();
          let srv = await tls13ServerHandshake(new TcpTlsTransport(sock), {
            certificateChain: [leafDer2.clone()],
            privateKey: leafKey2.clone(),
            alpnProtocols: ["h2"],
            sessionStore: srvStore.clone(),
            sendSessionTicket: connIdx === 0,
          });
          try {
            const isResumed = srv.sessionInfo().resumed;
            const msg = await srv.read(1024);
            const prefix = isResumed ? "resumed:" : "full:";
            await srv.write(utf8(prefix + fromUtf8(msg!)));
            await serverResultsTx.send(isResumed ? "resumed" : "full");
          } finally {
            await srv.close();
          }
        } catch (e) {
          await serverResultsTx.send("err: " + e.message);
        }
      }
    });

    // First TCP connection: full handshake + collect ticket
    let tcpTicket: Tls13SessionTicket | null = null;
    let c1 = await tls13Connect("127.0.0.1", port, {
      serverName: "localhost",
      trustedRoots: [pki2.caDer.clone()],
      alpnProtocols: ["h2"],
      nowMs: FIXED_NOW_MS,
    });
    try {
      assert(c1.sessionInfo().resumed === false, "TCP conn 1 full handshake");
      await c1.write(utf8("one"));
      const r1 = await c1.read(1024);
      same(fromUtf8(r1!), "full:one", "TCP conn 1 reply");
      let ts = c1.takeTickets();
      assert(ts.length === 1, "TCP conn 1 received ticket");
      tcpTicket = ts.pop()!;
    } finally {
      await c1.close();
    }
    same((await serverResults.receive()) ?? "", "full", "server saw conn 1 as full");

    // Second TCP connection: PSK resumption!
    let c2 = await tls13Connect("127.0.0.1", port, {
      serverName: "localhost",
      trustedRoots: [pki2.caDer.clone()],
      alpnProtocols: ["h2"],
      resumptionTicket: tcpTicket!,
      nowMs: FIXED_NOW_MS,
    });
    try {
      assert(c2.sessionInfo().resumed === true, "TCP conn 2 resumed via PSK");
      same(c2.sessionInfo().alpnProtocol ?? "", "h2", "TCP conn 2 ALPN preserved");
      await c2.write(utf8("two"));
      const r2 = await c2.read(1024);
      same(fromUtf8(r2!), "resumed:two", "TCP conn 2 resumed reply");
    } finally {
      await c2.close();
    }
    same((await serverResults.receive()) ?? "", "resumed", "server saw conn 2 as resumed");
  } catch (e) {
    assert(false, "PSK resumption test failed: " + e.message);
  }
});

// ============================================================================
// 8. Security Regression Tests
// ============================================================================

test("X.509 rejects non-CA intermediate without BasicConstraints and unrecognized critical extension", () => {
  const rootKey: Tls13PrivateKey = { kind: "ed25519", seed: makeSeed(0x51 as u8) };
  const interKey: Tls13PrivateKey = { kind: "ed25519", seed: makeSeed(0x52 as u8) };
  const leafKey: Tls13PrivateKey = { kind: "ed25519", seed: makeSeed(0x53 as u8) };

  const rootDer = buildX509Certificate({
    subjectCn: "Root CA",
    subjectKey: rootKey.clone(),
    isCa: true,
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x01 as u8],
  });
  // Intermediate omits BasicConstraints completely (defaults to cA=FALSE per RFC 5280)
  const nonCaInterDer = buildX509Certificate({
    subjectCn: "Non-CA Intermediate",
    issuerCn: "Root CA",
    subjectKey: interKey.clone(),
    issuerKey: rootKey.clone(),
    omitBasicConstraints: true,
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x02 as u8],
  });
  const leafDer = buildX509Certificate({
    subjectCn: "leaf.example.test",
    issuerCn: "Non-CA Intermediate",
    subjectKey: leafKey.clone(),
    issuerKey: interKey.clone(),
    dnsNames: ["leaf.example.test"],
    isCa: false,
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x03 as u8],
  });

  let nonCaRejected = false;
  try {
    verifyX509Chain(
      [leafDer, nonCaInterDer],
      [rootDer.clone()],
      "leaf.example.test",
      FIXED_NOW_MS,
    );
  } catch (e) {
    if (e instanceof TlsError) {
      same(e.code, "bad_certificate", "non-CA intermediate without BasicConstraints code");
      nonCaRejected = true;
    }
  }
  assert(nonCaRejected, "non-CA intermediate without BasicConstraints must be rejected");

  // Certificate with an unrecognized critical extension (OID 1.2.3.4.5.6)
  const critExtCertDer = buildX509Certificate({
    subjectCn: "crit.example.test",
    issuerCn: "Root CA",
    subjectKey: leafKey.clone(),
    issuerKey: rootKey.clone(),
    dnsNames: ["crit.example.test"],
    extraExtensions: [
      {
        oidBody: [0x2a as u8, 0x03 as u8, 0x04 as u8, 0x05 as u8, 0x06 as u8],
        critical: true,
        value: [0x05 as u8, 0x00 as u8],
      },
    ],
    notBeforeMs: NOT_BEFORE_MS,
    notAfterMs: NOT_AFTER_MS,
    serialBytes: [0x04 as u8],
  });

  let critRejected = false;
  try {
    parseX509Certificate(critExtCertDer);
  } catch (e) {
    if (e instanceof TlsError) {
      same(e.code, "bad_certificate", "unrecognized critical extension code");
      critRejected = true;
    }
  }
  assert(critRejected, "unrecognized critical X.509 extension must be rejected");
});

test("TLS 1.3 rejects plaintext close_notify alert injected after encryption", async () => {
  try {
    const pki = makeEd25519Pki();
    const injectArmed = shared<{ armed: Atomic<i64> }>({ armed: new Atomic(0) });
    const hookFlag = injectArmed.clone();

    const pair = createMemoryTransportPair(null, (wireBytes: u8[]): u8[] => {
      if (hookFlag.armed.load() === 1) {
        // Replace server's encrypted app record with a plaintext close_notify alert
        return [
          0x15 as u8,
          0x03 as u8,
          0x03 as u8,
          0x00 as u8,
          0x02 as u8,
          0x01 as u8,
          0x00 as u8,
        ];
      }
      return wireBytes;
    });

    const srvTransport = pair.server;
    const leafDer = pki.leafDer.clone();
    const leafKey = pki.leafKey.clone();
    const srvFlag = injectArmed.clone();
    const srvDone = new Channel<string>(1);
    const srvDoneTx = srvDone.clone();

    spawn(async () => {
      try {
        let srv = await tls13ServerHandshake(srvTransport, {
          certificateChain: [leafDer],
          privateKey: leafKey,
        });
        try {
          const req = await srv.read(1024);
          assert(req !== null, "server read trigger");
          srvFlag.armed.store(1);
          await srv.write(utf8("should be replaced by plaintext alert"));
          await srvDoneTx.send("ok");
        } finally {
          await srv.close();
        }
      } catch (e) {
        await srvDoneTx.send("err: " + e.message);
      }
    });

    let cli = await tls13ClientHandshake(pair.client, {
      serverName: "localhost",
      trustedRoots: [pki.caDer.clone()],
      nowMs: FIXED_NOW_MS,
    });
    let rejected = false;
    try {
      await cli.write(utf8("go"));
      await cli.read(1024);
    } catch (e) {
      if (e instanceof TlsError) {
        same(e.code, "unexpected_message", "plaintext alert after encryption code");
        rejected = true;
      }
    } finally {
      await cli.close();
    }
    assert(rejected, "plaintext close_notify after encryption must be rejected");
    await srvDone.receive();
  } catch (e) {
    assert(false, "plaintext alert injection test failed: " + e.message);
  }
});

test("TLS 1.3 rejects post-handshake CCS and handshake CCS flood", async () => {
  try {
    // 1. Post-handshake CCS rejected
    {
      const pki = makeEd25519Pki();
      const injectCcs = shared<{ armed: Atomic<i64> }>({ armed: new Atomic(0) });
      const hookFlag = injectCcs.clone();
      const pair = createMemoryTransportPair(null, (wireBytes: u8[]): u8[] => {
        if (hookFlag.armed.load() === 1) {
          return [0x14 as u8, 0x03 as u8, 0x03 as u8, 0x00 as u8, 0x01 as u8, 0x01 as u8];
        }
        return wireBytes;
      });
      const srvTransport = pair.server;
      const leafDer = pki.leafDer.clone();
      const leafKey = pki.leafKey.clone();
      const srvFlag = injectCcs.clone();
      const srvDone = new Channel<string>(1);
      const srvDoneTx = srvDone.clone();

      spawn(async () => {
        try {
          let srv = await tls13ServerHandshake(srvTransport, {
            certificateChain: [leafDer],
            privateKey: leafKey,
          });
          try {
            await srv.read(1024);
            srvFlag.armed.store(1);
            await srv.write(utf8("trigger"));
            await srvDoneTx.send("ok");
          } finally {
            await srv.close();
          }
        } catch (e) {
          await srvDoneTx.send("err: " + e.message);
        }
      });

      let cli = await tls13ClientHandshake(pair.client, {
        serverName: "localhost",
        trustedRoots: [pki.caDer.clone()],
        nowMs: FIXED_NOW_MS,
      });
      let rejected = false;
      try {
        await cli.write(utf8("go"));
        await cli.read(1024);
      } catch (e) {
        if (e instanceof TlsError) {
          same(e.code, "unexpected_message", "post-handshake CCS code");
          rejected = true;
        }
      } finally {
        await cli.close();
      }
      assert(rejected, "post-handshake CCS must be rejected");
      await srvDone.receive();
    }

    // 2. Handshake CCS flood (> 2 CCS records) rejected
    {
      const pki = makeEd25519Pki();
      const injected = shared<{ done: Atomic<i64> }>({ done: new Atomic(0) });
      const hookFlag = injected.clone();
      const pair = createMemoryTransportPair(null, (wireBytes: u8[]): u8[] => {
        if (hookFlag.done.load() === 0) {
          hookFlag.done.store(1);
          // Prepend 3 CCS records before ServerHello
          const ccs: u8[] = [
            0x14 as u8, 0x03 as u8, 0x03 as u8, 0x00 as u8, 0x01 as u8, 0x01 as u8,
            0x14 as u8, 0x03 as u8, 0x03 as u8, 0x00 as u8, 0x01 as u8, 0x01 as u8,
            0x14 as u8, 0x03 as u8, 0x03 as u8, 0x00 as u8, 0x01 as u8, 0x01 as u8,
          ];
          let out: u8[] = [];
          for (let i: usize = 0; i < ccs.length; i++) out.push(ccs[i]!);
          for (let i: usize = 0; i < wireBytes.length; i++) out.push(wireBytes[i]!);
          return out;
        }
        return wireBytes;
      });
      const srvTransport = pair.server;
      const leafDer = pki.leafDer.clone();
      const leafKey = pki.leafKey.clone();

      spawn(async () => {
        try {
          let srv = await tls13ServerHandshake(srvTransport, {
            certificateChain: [leafDer],
            privateKey: leafKey,
          });
          await srv.close();
        } catch (_e) {
          // Expected
        }
      });

      let rejected = false;
      try {
        let cli = await tls13ClientHandshake(pair.client, {
          serverName: "localhost",
          trustedRoots: [pki.caDer.clone()],
          nowMs: FIXED_NOW_MS,
        });
        await cli.close();
      } catch (e) {
        if (e instanceof TlsError) {
          same(e.code, "unexpected_message", "CCS flood code");
          rejected = true;
        }
      }
      assert(rejected, "handshake CCS flood must be rejected");
    }
  } catch (e) {
    assert(false, "CCS security regression test failed: " + e.message);
  }
});

test("TLS 1.3 rejects coalesced handshake bytes across key-change boundary", async () => {
  const pki = makeEd25519Pki();
  const injected = shared<{ done: Atomic<i64> }>({ done: new Atomic(0) });
  const hookFlag = injected.clone();

  const pair = createMemoryTransportPair(null, (wireBytes: u8[]): u8[] => {
    if (hookFlag.done.load() === 0 && wireBytes.length >= 5 && wireBytes[0]! === (0x16 as u8)) {
      hookFlag.done.store(1);
      // Append 1 trailing handshake byte into the plaintext ServerHello TLS record
      const origLen: usize = (((wireBytes[3]! as usize) << 8) | (wireBytes[4]! as usize)) as usize;
      const newLen = origLen + 1;
      let out = wireBytes.clone();
      out[3] = ((newLen >> 8) & 0xff) as u8;
      out[4] = (newLen & 0xff) as u8;
      out.push(0x08 as u8);
      return out;
    }
    return wireBytes;
  });

  const srvTransport = pair.server;
  const leafDer = pki.leafDer.clone();
  const leafKey = pki.leafKey.clone();

  spawn(async () => {
    try {
      let srv = await tls13ServerHandshake(srvTransport, {
        certificateChain: [leafDer],
        privateKey: leafKey,
      });
      await srv.close();
    } catch (_e) {
      // Expected
    }
  });

  let rejected = false;
  try {
    let cli = await tls13ClientHandshake(pair.client, {
      serverName: "localhost",
      trustedRoots: [pki.caDer.clone()],
      nowMs: FIXED_NOW_MS,
    });
    await cli.close();
  } catch (e) {
    if (e instanceof TlsError) {
      same(e.code, "unexpected_message", "coalesced handshake across key boundary code");
      rejected = true;
    }
  }
  assert(rejected, "coalesced handshake bytes across key-change boundary must be rejected");
});
