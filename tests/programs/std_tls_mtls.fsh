// expect: validation missing ca: ok
// expect: validation bad ca: ok
// expect: require valid: 200 CN=alice.client|CN=Test mTLS CA 1|DNS:alice.example.com,IP Address:127.0.0.1,URI:spiffe://cluster.local/ns/default/sa/alice,email:alice@example.com|true
// expect: require missing: refused
// expect: require expired: refused
// expect: require selfsigned: refused
// expect: require wrongpurpose: refused
// expect: optional none: 200 null
// expect: optional valid: 200 CN=alice.client
// expect: optional expired: refused
// expect: optional selfsigned: refused
// expect: optional wrongpurpose: refused
// expect: reload before client2: refused
// expect: reload after client2: 200 CN=bob.client|CN=Test mTLS CA 2|DNS:bob.example.com
// expect: reload after client1: refused
// expect: tls.listen open kept: pong
// expect: tls.listen client2: CN=bob.client|CN=Test mTLS CA 2|DNS:bob.example.com
// expect: tls.listen client1 after reload: refused
// expect: plain http: 200 null

import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import * as tls from "std:tls";

function runOpenssl(args: string[], cwd: string): void throws Error {
  const res = spawnSync("openssl", args, { cwd: cwd });
  if (res.status !== 0) {
    const err = new TextDecoder().decode(res.stderr);
    throw new Error("openssl failed: " + args.join(" ") + "\n" + err);
  }
}

type Fixtures = {
  dir: string;
  ca1: string;
  ca2: string;
  serverCert: string;
  serverKey: string;
  client1Cert: string;
  client1Key: string;
  client2Cert: string;
  client2Key: string;
  expiredCert: string;
  expiredKey: string;
  selfSignedCert: string;
  selfSignedKey: string;
  wrongPurposeCert: string;
  wrongPurposeKey: string;
};

function makeFixtures(): Fixtures throws IoError | Error {
  const dir = mkdtempSync("/tmp/fish-mtls-");

  // CA 1
  runOpenssl(
    [
      "req",
      "-x509",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "ca1.key",
      "-out",
      "ca1.pem",
      "-days",
      "30",
      "-subj",
      "/CN=Test mTLS CA 1",
    ],
    dir,
  );

  // CA 2
  runOpenssl(
    [
      "req",
      "-x509",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "ca2.key",
      "-out",
      "ca2.pem",
      "-days",
      "30",
      "-subj",
      "/CN=Test mTLS CA 2",
    ],
    dir,
  );

  // Server cert signed by CA 1
  writeFileSync(
    join(dir, "server.ext"),
    "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost,IP:127.0.0.1\n",
  );
  runOpenssl(
    [
      "req",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "server.key",
      "-out",
      "server.csr",
      "-subj",
      "/CN=localhost",
    ],
    dir,
  );
  runOpenssl(
    [
      "x509",
      "-req",
      "-in",
      "server.csr",
      "-CA",
      "ca1.pem",
      "-CAkey",
      "ca1.key",
      "-CAcreateserial",
      "-out",
      "server.pem",
      "-days",
      "30",
      "-extfile",
      "server.ext",
    ],
    dir,
  );

  // Valid client 1 signed by CA 1 with DNS, IP, URI, and email SANs
  writeFileSync(
    join(dir, "client1.ext"),
    "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=clientAuth\nsubjectAltName=DNS:alice.example.com,IP:127.0.0.1,URI:spiffe://cluster.local/ns/default/sa/alice,email:alice@example.com\n",
  );
  runOpenssl(
    [
      "req",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "client1.key",
      "-out",
      "client1.csr",
      "-subj",
      "/CN=alice.client",
    ],
    dir,
  );
  runOpenssl(
    [
      "x509",
      "-req",
      "-in",
      "client1.csr",
      "-CA",
      "ca1.pem",
      "-CAkey",
      "ca1.key",
      "-CAcreateserial",
      "-out",
      "client1.pem",
      "-days",
      "30",
      "-extfile",
      "client1.ext",
    ],
    dir,
  );

  // Valid client 2 signed by CA 2
  writeFileSync(
    join(dir, "client2.ext"),
    "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=clientAuth\nsubjectAltName=DNS:bob.example.com\n",
  );
  runOpenssl(
    [
      "req",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "client2.key",
      "-out",
      "client2.csr",
      "-subj",
      "/CN=bob.client",
    ],
    dir,
  );
  runOpenssl(
    [
      "x509",
      "-req",
      "-in",
      "client2.csr",
      "-CA",
      "ca2.pem",
      "-CAkey",
      "ca2.key",
      "-CAcreateserial",
      "-out",
      "client2.pem",
      "-days",
      "30",
      "-extfile",
      "client2.ext",
    ],
    dir,
  );

  // Expired client cert signed by CA 1 using openssl ca
  writeFileSync(join(dir, "index.txt"), "");
  writeFileSync(join(dir, "serial"), "1000\n");
  writeFileSync(
    join(dir, "ca.cnf"),
    "[ca]\ndefault_ca = CA_default\n[CA_default]\ndir = .\ndatabase = $dir/index.txt\nnew_certs_dir = $dir\nserial = $dir/serial\nprivate_key = $dir/ca1.key\ncertificate = $dir/ca1.pem\ndefault_md = sha256\npolicy = policy_any\nx509_extensions = v3_client\n[policy_any]\ncommonName = supplied\n[v3_client]\nbasicConstraints = CA:FALSE\nkeyUsage = digitalSignature\nextendedKeyUsage = clientAuth\n",
  );
  runOpenssl(
    [
      "req",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "expired.key",
      "-out",
      "expired.csr",
      "-subj",
      "/CN=expired.client",
    ],
    dir,
  );
  runOpenssl(
    [
      "ca",
      "-batch",
      "-config",
      "ca.cnf",
      "-startdate",
      "20200101000000Z",
      "-enddate",
      "20200102000000Z",
      "-in",
      "expired.csr",
      "-out",
      "expired.pem",
    ],
    dir,
  );

  // Self-signed client cert (not signed by CA 1 or CA 2)
  runOpenssl(
    [
      "req",
      "-x509",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "selfsigned.key",
      "-out",
      "selfsigned.pem",
      "-days",
      "30",
      "-subj",
      "/CN=untrusted.client",
    ],
    dir,
  );

  // Wrong-purpose cert: signed by CA 1, but extendedKeyUsage is serverAuth ONLY
  writeFileSync(
    join(dir, "wrongpurpose.ext"),
    "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth\n",
  );
  runOpenssl(
    [
      "req",
      "-newkey",
      "ec",
      "-pkeyopt",
      "ec_paramgen_curve:prime256v1",
      "-nodes",
      "-keyout",
      "wrongpurpose.key",
      "-out",
      "wrongpurpose.csr",
      "-subj",
      "/CN=server-only.client",
    ],
    dir,
  );
  runOpenssl(
    [
      "x509",
      "-req",
      "-in",
      "wrongpurpose.csr",
      "-CA",
      "ca1.pem",
      "-CAkey",
      "ca1.key",
      "-CAcreateserial",
      "-out",
      "wrongpurpose.pem",
      "-days",
      "30",
      "-extfile",
      "wrongpurpose.ext",
    ],
    dir,
  );

  return {
    dir: dir,
    ca1: readFileSync(join(dir, "ca1.pem"), "utf8"),
    ca2: readFileSync(join(dir, "ca2.pem"), "utf8"),
    serverCert: readFileSync(join(dir, "server.pem"), "utf8"),
    serverKey: readFileSync(join(dir, "server.key"), "utf8"),
    client1Cert: readFileSync(join(dir, "client1.pem"), "utf8"),
    client1Key: readFileSync(join(dir, "client1.key"), "utf8"),
    client2Cert: readFileSync(join(dir, "client2.pem"), "utf8"),
    client2Key: readFileSync(join(dir, "client2.key"), "utf8"),
    expiredCert: readFileSync(join(dir, "expired.pem"), "utf8"),
    expiredKey: readFileSync(join(dir, "expired.key"), "utf8"),
    selfSignedCert: readFileSync(join(dir, "selfsigned.pem"), "utf8"),
    selfSignedKey: readFileSync(join(dir, "selfsigned.key"), "utf8"),
    wrongPurposeCert: readFileSync(join(dir, "wrongpurpose.pem"), "utf8"),
    wrongPurposeKey: readFileSync(join(dir, "wrongpurpose.key"), "utf8"),
  };
}

async function fetchStatusOrRefused(
  url: string,
  ca: string,
  cert: string,
  key: string,
): Promise<string> {
  try {
    let res: Response;
    if (cert.length > 0) {
      res = await fetch(url, { tls: { ca: ca, cert: cert, key: key } });
    } else {
      res = await fetch(url, { tls: { ca: ca } });
    }
    const body = await res.text();
    return String(res.status) + " " + body;
  } catch (_e) {
    return "refused";
  }
}

async function tlsEchoLoop(listener: TlsListener): Promise<void> {
  while (true) {
    let conn: TcpStream;
    try {
      conn = await listener.accept();
    } catch (_e) {
      return;
    }
    spawn(async () => {
      try {
        while (true) {
          const chunk = await conn.read(4096);
          if (chunk.length === 0) return;
          const msg = new TextDecoder().decode(chunk);
          if (msg === "ping") {
            await conn.write(new TextEncoder().encode("pong"));
          } else if (msg === "who") {
            const c = tls.clientCertificate(conn);
            const reply =
              c === null
                ? "null"
                : c.subject +
                  "|" +
                  c.issuer +
                  "|" +
                  c.subjectAltNames.join(",");
            await conn.write(new TextEncoder().encode(reply));
          }
        }
      } catch (_e) {
        return;
      }
    });
  }
}

async function main(): Promise<void> throws IoError | AbortError | Error {
  const f = makeFixtures();
  try {
    // 1. Validation: clientAuth without CA or with invalid CA must fail before listening.
    try {
      await tls.listen("127.0.0.1", 0, {
        cert: f.serverCert.clone(),
        key: f.serverKey.clone(),
        clientAuth: "require",
      });
      console.log("validation missing ca: unexpected");
    } catch (_e) {
      console.log("validation missing ca: ok");
    }
    try {
      await serve(
        {
          port: 0,
          hostname: "127.0.0.1",
          tls: {
            cert: f.serverCert.clone(),
            key: f.serverKey.clone(),
            ca: "not a pem certificate",
            clientAuth: "require",
          },
        },
        async (_req: Request) => new Response("no"),
      );
      console.log("validation bad ca: unexpected");
    } catch (_e) {
      console.log("validation bad ca: ok");
    }

    // 2. serve with clientAuth: "require" and CA 1
    const reqServer = await serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        tls: {
          cert: f.serverCert.clone(),
          key: f.serverKey.clone(),
          ca: f.ca1.clone(),
          clientAuth: "require",
        },
      },
      async (req: Request) => {
        const c = req.clientCertificate;
        if (c === null) return new Response("null");
        const ok =
          c.valid &&
          c.serialNumber.length > 0 &&
          c.fingerprint256.length > 0 &&
          c.notBefore.length > 0 &&
          c.notAfter.length > 0;
        return new Response(
          c.subject +
            "|" +
            c.issuer +
            "|" +
            c.subjectAltNames.join(",") +
            "|" +
            String(ok),
        );
      },
    );
    const reqUrl = "https://localhost:" + String(reqServer.port) + "/";
    const rValid = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.client1Cert.clone(),
      f.client1Key.clone(),
    );
    console.log("require valid:", rValid);
    const rMissing = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      "",
      "",
    );
    console.log("require missing:", rMissing);
    const rExpired = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.expiredCert.clone(),
      f.expiredKey.clone(),
    );
    console.log("require expired:", rExpired);
    const rSelf = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.selfSignedCert.clone(),
      f.selfSignedKey.clone(),
    );
    console.log("require selfsigned:", rSelf);
    const rWrong = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.wrongPurposeCert.clone(),
      f.wrongPurposeKey.clone(),
    );
    console.log("require wrongpurpose:", rWrong);

    // 3. serve with clientAuth: "optional" and CA 1
    const optServer = await serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        tls: {
          cert: f.serverCert.clone(),
          key: f.serverKey.clone(),
          ca: f.ca1.clone(),
          clientAuth: "optional",
        },
      },
      async (req: Request) => {
        const c = req.clientCertificate;
        return new Response(c === null ? "null" : c.subject);
      },
    );
    const optUrl = "https://localhost:" + String(optServer.port) + "/";
    const oNone = await fetchStatusOrRefused(
      optUrl.clone(),
      f.ca1.clone(),
      "",
      "",
    );
    console.log("optional none:", oNone);
    const oValid = await fetchStatusOrRefused(
      optUrl.clone(),
      f.ca1.clone(),
      f.client1Cert.clone(),
      f.client1Key.clone(),
    );
    console.log("optional valid:", oValid);
    const oExpired = await fetchStatusOrRefused(
      optUrl.clone(),
      f.ca1.clone(),
      f.expiredCert.clone(),
      f.expiredKey.clone(),
    );
    console.log("optional expired:", oExpired);
    const oSelf = await fetchStatusOrRefused(
      optUrl.clone(),
      f.ca1.clone(),
      f.selfSignedCert.clone(),
      f.selfSignedKey.clone(),
    );
    console.log("optional selfsigned:", oSelf);
    const oWrong = await fetchStatusOrRefused(
      optUrl.clone(),
      f.ca1.clone(),
      f.wrongPurposeCert.clone(),
      f.wrongPurposeKey.clone(),
    );
    console.log("optional wrongpurpose:", oWrong);
    optServer.stop();
    await optServer.finished;

    // 4. Live CA reload on reqServer: CA1 -> CA2
    const beforeC2 = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.client2Cert.clone(),
      f.client2Key.clone(),
    );
    console.log("reload before client2:", beforeC2);
    reqServer.reloadTls({ ca: f.ca2.clone() });
    const afterC2 = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.client2Cert.clone(),
      f.client2Key.clone(),
    );
    // Strip trailing "|true" for concise expect match
    console.log("reload after client2:", afterC2.replace("|true", ""));
    const afterC1 = await fetchStatusOrRefused(
      reqUrl.clone(),
      f.ca1.clone(),
      f.client1Cert.clone(),
      f.client1Key.clone(),
    );
    console.log("reload after client1:", afterC1);
    reqServer.stop();
    await reqServer.finished;

    // 5. tls.listen + tls.connect with requestCert/rejectUnauthorized + live reload keeping open conn
    const listener = await tls.listen("127.0.0.1", 0, {
      cert: f.serverCert.clone(),
      key: f.serverKey.clone(),
      ca: f.ca1.clone(),
      requestCert: true,
      rejectUnauthorized: true,
    });
    const tlsPort = listener.port;
    spawn(tlsEchoLoop(listener.clone()));

    const openConn = await tls.connect("127.0.0.1", tlsPort, {
      serverName: "localhost",
      ca: f.ca1.clone(),
      cert: f.client1Cert.clone(),
      key: f.client1Key.clone(),
    });
    // Complete handshake under CA1 before reloading
    await openConn.write(new TextEncoder().encode("ping"));
    const _firstPong = await openConn.read(16);
    // Swap CA live from CA1 -> CA2 while openConn is still alive
    listener.reload({ ca: f.ca2.clone() });
    await openConn.write(new TextEncoder().encode("ping"));
    const pongBytes = await openConn.read(16);
    const pong = new TextDecoder().decode(pongBytes);
    console.log("tls.listen open kept:", pong);

    const conn2 = await tls.connect("127.0.0.1", tlsPort, {
      serverName: "localhost",
      ca: f.ca1.clone(),
      cert: f.client2Cert.clone(),
      key: f.client2Key.clone(),
    });
    await conn2.write(new TextEncoder().encode("who"));
    const whoBytes = await conn2.read(256);
    const who = new TextDecoder().decode(whoBytes);
    console.log("tls.listen client2:", who);

    try {
      const bad = await tls.connect("127.0.0.1", tlsPort, {
        serverName: "localhost",
        ca: f.ca1.clone(),
        cert: f.client1Cert.clone(),
        key: f.client1Key.clone(),
      });
      await bad.write(new TextEncoder().encode("who"));
      const got = await bad.read(256);
      console.log(
        "tls.listen client1 after reload:",
        got.length === 0 ? "refused" : "unexpected",
      );
    } catch (_e) {
      console.log("tls.listen client1 after reload: refused");
    }

    // 6. Plain HTTP has req.clientCertificate === null
    const plainServer = await serve(
      { port: 0, hostname: "127.0.0.1" },
      async (req: Request) =>
        new Response(req.clientCertificate === null ? "null" : "present"),
    );
    const plainRes = await fetch(
      "http://127.0.0.1:" + String(plainServer.port) + "/",
    );
    const plainBody = await plainRes.text();
    console.log("plain http:", plainRes.status, plainBody);
    plainServer.stop();
    await plainServer.finished;
  } finally {
    rmSync(f.dir, { recursive: true, force: true });
  }
}
