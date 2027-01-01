// expect: rsa relaxed verify: true
// expect: rsa relaxed tampered body: false
// expect: rsa relaxed tampered header: false
// expect: rsa simple verify: true
// expect: rsa simple empty body bh: frcCV1k9oG9oKj3dpUqdJg1PxRT2RSN/XKdLCPjaYaY=
// expect: rsa relaxed empty body bh: 47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=
// expect: ed25519 relaxed verify: true
// expect: ed25519 simple verify: true
// expect: ed25519 wrong key: false
// expect: dkim validation: ok
// expect: dkim verify unknown c: false
// expect: dkim verify duplicate tag: false
// expect: smtp rsa dkim verify: true
// expect: smtp ed25519 dkim verify: true
// expect: pool before close: conns=3 auth=3 rset=2 data=5 quit=2
// expect: pool after close: quit=3
// expect: send after close: ECONNECTION
// expect: rate limit elapsed ok: true
import {
  createTransport,
  signDkim,
  verifyDkim,
  SmtpError,
  type DkimOptions,
} from "std:smtp";

// Test-only keys generated with openssl genpkey.
const RSA_PRIV =
  "-----BEGIN PRIVATE KEY-----\nMIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDdJ1ZdKNPwciPg\nxRz5M6JL/94od6JuxzuLHX5vI8XZabCLFLTNuKX+A3sjGo12fkmQEVBZJzmQisZp\nsQZI3kG6Ny0jBIrU74dtKMVtqqkceBNvXOQFqvho2NelgBLskv4LV9surZr38x8C\nqgqGVvbm4bk13FUAb2w+kj3AD7BCfo2rVZ3ZPC3sSVJNZvx7asNyL+YLe4KScYN9\nAzNJTFulBIofFViwtVhls7hBNuoApyfV5qY+uB3+VM116M6o3/2B/4l0l19h8rht\nuCXvwt0WTZHFXzOsF/6v6wJxTCQxzSyYgMxviOJZ2lAReYoXx58yCJOQdPECTWYo\nZH/lU529AgMBAAECggEACYOtPAHLKG+Iqp1gUzpM868U3DHVa6WnoqMIsvhbhTB+\nV2VzJ9yXS5fTvt1gE6Z4PLn59nPxDo5h3d8vUYg6VKwWBYkm/eU2MtSLtd2fO+nQ\nkDxzVOkXmc8ma+jYJ5RlWJCVjesLHTq47VDqdgAczC8O3EnX4FZq1kBNZstl/l5F\n9xEIMovK/LZvqH0uLTRGdQTyLrwv4gMVwtzEZqFwfkJ8yFMk3wjtquStFHk91ffJ\nezNzTK1Au1CORj793w82jmpGK+SoC9cof8ieeZS9GRePUuqBWR64RzUga/JbMae9\npGjydeI9ZLlVPB/wZ98CVsjFqDj5RXPcEeEo4WBUUwKBgQD10Ex6I9TxWzrQ9eOw\nEbn2tQSy/YysJZjDnQA90GAHrYxsesAnxVHGRZo3u0mZ2t29oWP6kKM/EhQtUXv6\n7hDfgKvqcHliU01hNjG10YNP2zD8ZZPAvT5upViGMh/mpC890EGKFchdwwsksC7A\nDfFaaQhLppLxpHsHTl3udFnXswKBgQDmUW8rpWyLjxDsTn5KJ0cNimwlU+c+0qHW\nn9Dn/5amhxxRI/Qcs3oGRR0ACGrbLtrxcnwtu+xWrU326oSyIWaw5t/7+esOrAXH\n5nqQyWE4iIvoRfqMWDZ02rsyGt/eN1IugerUl+JE2nowGvRk0V6UheSAqWfU7Qp7\nBa2E0T78zwKBgQCJ8/i3o1xih7yegSDjM0+WcUjN2xYTlpYBUh9MkaETLgbc6pbk\nuwyFpZJDLMzFl9tSDT065el4AAFq3Ywi63B0vpW84Jp+4BlRMUT8sTRsoKsBO1CM\nnqhnGExyI7dbjVEl87aUdF0aodejI21ZQ3nsL34EVtuo2ZJiK0z0AkBZmQKBgQDE\n5oHAMqBlf13caA6XnpSkAt8J2n0rvC8XqXGTpXJJ0+BljfM4Rkff7F4qlQelcp1D\nJbj78FjQkUDCAySGlP+R5Q9AABzwYihfCa9m8ILpLfNOE+Vq7k8//29iGo+hDnJ3\nyCHWtjJ+4rjrP2AIgOX227DKPgnCgxQesG/zyF+tCQKBgFQnPL/3hKIldh8Y1+Ld\nPqk8BNXxDq7ZOOAhOzcLGQTmqqz+QQsFN8vjJcyjRvqlK5gqK1y4TqSJzK1B3Q0N\nHfSkq4Xlj516AdS1J/gnrP7ARwXDTQSyPZKnXDMQIaYT2F4bP1SzUl+oAt/9wuwB\nfbeGXPJ+AIOi4l51ieJMPsY2\n-----END PRIVATE KEY-----\n";
const RSA_PUB =
  "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA3SdWXSjT8HIj4MUc+TOi\nS//eKHeibsc7ix1+byPF2WmwixS0zbil/gN7IxqNdn5JkBFQWSc5kIrGabEGSN5B\nujctIwSK1O+HbSjFbaqpHHgTb1zkBar4aNjXpYAS7JL+C1fbLq2a9/MfAqoKhlb2\n5uG5NdxVAG9sPpI9wA+wQn6Nq1Wd2Twt7ElSTWb8e2rDci/mC3uCknGDfQMzSUxb\npQSKHxVYsLVYZbO4QTbqAKcn1eamPrgd/lTNdejOqN/9gf+JdJdfYfK4bbgl78Ld\nFk2RxV8zrBf+r+sCcUwkMc0smIDMb4jiWdpQEXmKF8efMgiTkHTxAk1mKGR/5VOd\nvQIDAQAB\n-----END PUBLIC KEY-----\n";
const ED_PRIV =
  "-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEICdccPUudaLoNOVAWdQYgYsmffc2rrNob9PaP0H/D0/P\n-----END PRIVATE KEY-----\n";
const ED_PUB =
  "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAeEiaXeLNgqVBHsRtJxxYYAkvZnW1aFa4S/+FlU0Rpss=\n-----END PUBLIC KEY-----\n";

type Stats = {
  conns: i64;
  auth: i64;
  rset: i64;
  data: i64;
  quit: i64;
  messages: string[];
};

async function nextLine(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
): Promise<string | null> throws IoError | AbortError {
  while (true) {
    for (let i: i64 = 0; i + 1 < (buffer.length as i64); i++) {
      if (buffer[i as usize] === 13 && buffer[(i + 1) as usize] === 10) {
        const line = new TextDecoder().decode(buffer.slice(0, i));
        const rest = buffer.splice(i + 2);
        buffer.splice(0);
        for (const b of rest) buffer.push(b);
        return line;
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

async function say(
  conn: Ref<TcpStream>,
  text: string,
): Promise<void> throws IoError | AbortError {
  await conn.write(new TextEncoder().encode(text + "\r\n"));
}

async function serveMock(
  conn: TcpStream,
  stats: shared<{ lock: Lock<Stats> }>,
): Promise<void> {
  stats.lock.update((st) => {
    st.conns += 1;
  });
  let buffer: u8[] = [];
  try {
    await say(conn, "220 mock ESMTP");
    while (true) {
      const line = await nextLine(conn, buffer);
      if (line === null) return;
      const verb = line.split(" ")[0].toUpperCase();
      if (verb === "EHLO") {
        await say(conn, "250-mock\r\n250-AUTH PLAIN\r\n250 8BITMIME");
      } else if (verb === "AUTH") {
        stats.lock.update((st) => {
          st.auth += 1;
        });
        await say(conn, "235 2.7.0 Ok");
      } else if (verb === "RSET") {
        stats.lock.update((st) => {
          st.rset += 1;
        });
        await say(conn, "250 2.0.0 Ok");
      } else if (verb === "MAIL" || verb === "RCPT") {
        await say(conn, "250 2.1.0 Ok");
      } else if (verb === "DATA") {
        await say(conn, "354 End data with <CR><LF>.<CR><LF>");
        let lines: string[] = [];
        while (true) {
          const bodyLine = await nextLine(conn, buffer);
          if (bodyLine === null) return;
          if (bodyLine === ".") break;
          lines.push(bodyLine.startsWith("..") ? bodyLine.slice(1) : bodyLine);
        }
        const raw = lines.join("\r\n") + "\r\n";
        stats.lock.update((st) => {
          st.data += 1;
          st.messages.push(raw);
        });
        await say(conn, "250 2.0.0 Ok: queued");
      } else if (verb === "QUIT") {
        stats.lock.update((st) => {
          st.quit += 1;
        });
        await say(conn, "221 2.0.0 Bye");
        return;
      } else {
        await say(conn, "502 5.5.2 Unknown");
      }
    }
  } catch (e) {
    return;
  }
}

async function startMock(): Promise<{
  port: i64;
  stats: shared<{ lock: Lock<Stats> }>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const empty: string[] = [];
  const stats = shared({
    lock: new Lock<Stats>({
      conns: 0,
      auth: 0,
      rset: 0,
      data: 0,
      quit: 0,
      messages: empty,
    }),
  });
  const sCopy = stats.clone();
  spawn(async () => {
    while (true) {
      try {
        const conn = await listener.accept();
        spawn(serveMock(conn, sCopy.clone()));
      } catch (e) {
        return;
      }
    }
  });
  return { port: port, stats: stats };
}

function extractTag(signed: string, tag: string): string {
  const firstLineEnd = signed.indexOf("\r\n");
  const header = firstLineEnd >= 0 ? signed.slice(0, firstLineEnd) : signed;
  for (const part of header.split(";")) {
    const eq = part.indexOf("=");
    if (eq >= 0 && part.slice(0, eq).trim() === tag) {
      return part.slice(eq + 1).trim();
    }
  }
  return "";
}

async function main(): Promise<void> throws
  IoError | AbortError | TypeError | SmtpError {
  const sample =
    "From:  Alice  <alice@example.com>\r\n" +
    "To: bob@example.com\r\n" +
    "Subject: Folded  header\r\n" +
    "\twith   spaces  \r\n" +
    "Date: Thu, 31 Dec 2026 12:00:00 GMT\r\n" +
    "\r\n" +
    "Hello   world  \t\r\n" +
    "  indented  line  \r\n" +
    "\r\n\r\n";

  // 1. RSA-SHA256 relaxed/relaxed
  const rsaRelaxed = signDkim(sample, {
    domainName: "example.com",
    keySelector: "sel1",
    privateKey: RSA_PRIV,
    algorithm: "rsa-sha256",
    canonicalization: "relaxed/relaxed",
    timestamp: 1700000000,
  });
  console.log("rsa relaxed verify:", verifyDkim(rsaRelaxed, RSA_PUB));
  console.log(
    "rsa relaxed tampered body:",
    verifyDkim(rsaRelaxed.replace("Hello", "Hella"), RSA_PUB),
  );
  console.log(
    "rsa relaxed tampered header:",
    verifyDkim(
      rsaRelaxed.replace("bob@example.com", "eve@example.com"),
      RSA_PUB,
    ),
  );

  // 2. RSA-SHA256 simple/simple + empty body canonicalization check
  const rsaSimple = signDkim(sample, {
    domain: "example.com",
    selector: "sel1",
    privateKey: RSA_PRIV,
    algorithm: "rsa-sha256",
    canonicalization: "simple/simple",
  });
  console.log("rsa simple verify:", verifyDkim(rsaSimple, RSA_PUB));

  const emptyMsg = "From: a@example.com\r\nSubject: Empty\r\n\r\n";
  const emptySimple = signDkim(emptyMsg, {
    domain: "example.com",
    selector: "sel1",
    privateKey: RSA_PRIV,
    canonicalization: "simple/simple",
  });
  const emptyRelaxed = signDkim(emptyMsg, {
    domain: "example.com",
    selector: "sel1",
    privateKey: RSA_PRIV,
    canonicalization: "relaxed/relaxed",
  });
  console.log("rsa simple empty body bh:", extractTag(emptySimple, "bh"));
  console.log("rsa relaxed empty body bh:", extractTag(emptyRelaxed, "bh"));

  // 3. Ed25519-SHA256 (RFC 8463)
  const edRelaxed = signDkim(sample, {
    domain: "example.com",
    selector: "ed1",
    privateKey: ED_PRIV,
    algorithm: "ed25519-sha256",
    canonicalization: "relaxed/relaxed",
    headers: ["from", "to", "subject"],
  });
  console.log("ed25519 relaxed verify:", verifyDkim(edRelaxed, ED_PUB));
  const edSimple = signDkim(sample, {
    domain: "example.com",
    selector: "ed1",
    privateKey: ED_PRIV,
    algorithm: "ed25519-sha256",
    canonicalization: "simple/simple",
  });
  console.log("ed25519 simple verify:", verifyDkim(edSimple, ED_PUB));
  console.log("ed25519 wrong key:", verifyDkim(edRelaxed, RSA_PUB));

  // 4. DKIM option validation and verifyDkim tag checks
  let badOk = 0;
  try {
    signDkim(sample, { selector: "s", privateKey: RSA_PRIV });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, { domain: "example.com", privateKey: RSA_PRIV });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, {
      domain: "example.com",
      selector: "s",
      privateKey: "not-a-pem",
    });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, {
      domain: "example.com; b=fake",
      selector: "s",
      privateKey: RSA_PRIV,
    });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, {
      domain: "example.com",
      selector: "s; d=evil.com",
      privateKey: RSA_PRIV,
    });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, {
      domain: "example.com",
      selector: "s",
      privateKey: RSA_PRIV,
      headers: ["from; b=fake"],
    });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, {
      domain: "example.com",
      selector: "s",
      privateKey: RSA_PRIV,
      headers: ["from:to"],
    });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  try {
    signDkim(sample, {
      domain: "example.com",
      selector: "s",
      privateKey: RSA_PRIV,
      timestamp: -1,
    });
  } catch (e) {
    if (e instanceof TypeError) badOk += 1;
  }
  console.log("dkim validation:", badOk === 8 ? "ok" : "fail");
  console.log(
    "dkim verify unknown c:",
    verifyDkim(
      rsaRelaxed.replace("c=relaxed/relaxed", "c=bogus/relaxed"),
      RSA_PUB,
    ),
  );
  console.log(
    "dkim verify duplicate tag:",
    verifyDkim(rsaRelaxed.replace("v=1;", "v=1; v=1;"), RSA_PUB),
  );

  // 5. SMTP sendMail with RSA and Ed25519 DKIM
  const mockDkim = await startMock();
  const tRsa = createTransport({
    host: "127.0.0.1",
    port: mockDkim.port,
    dkim: {
      domainName: "example.com",
      keySelector: "sel1",
      privateKey: RSA_PRIV,
      algorithm: "rsa-sha256",
    },
  });
  await tRsa.sendMail({
    from: "alice@example.com",
    to: "bob@example.com",
    subject: "DKIM RSA",
    text: "Signed over SMTP with RSA",
  });
  const tEd = createTransport({
    host: "127.0.0.1",
    port: mockDkim.port,
    dkim: {
      domain: "example.com",
      selector: "ed1",
      privateKey: ED_PRIV,
      algorithm: "ed25519-sha256",
    },
  });
  await tEd.sendMail({
    from: "alice@example.com",
    to: "bob@example.com",
    subject: "DKIM Ed25519",
    text: "Signed over SMTP with Ed25519",
  });
  const dkimMsgs = mockDkim.stats.lock.update((st) => st.messages.clone());
  console.log("smtp rsa dkim verify:", verifyDkim(dkimMsgs[0], RSA_PUB));
  console.log("smtp ed25519 dkim verify:", verifyDkim(dkimMsgs[1], ED_PUB));

  // 6. Pooled connection reuse, maxMessages recycling, and close()
  const mockPool = await startMock();
  const pooled = createTransport({
    host: "127.0.0.1",
    port: mockPool.port,
    auth: { user: "ann", pass: "secret" },
    pool: true,
    maxConnections: 2,
    maxMessages: 2,
  });
  for (let i: i64 = 0; i < 5; i++) {
    await pooled.sendMail({
      from: "ann@example.com",
      to: "bob@example.com",
      subject: "Pooled " + String(i),
      text: "msg " + String(i),
    });
  }
  await sleep(20);
  const before = mockPool.stats.lock.update((st) => ({
    conns: st.conns,
    auth: st.auth,
    rset: st.rset,
    data: st.data,
    quit: st.quit,
  }));
  console.log(
    "pool before close: conns=" +
      String(before.conns) +
      " auth=" +
      String(before.auth) +
      " rset=" +
      String(before.rset) +
      " data=" +
      String(before.data) +
      " quit=" +
      String(before.quit),
  );
  await pooled.close();
  await sleep(20);
  const afterQuit = mockPool.stats.lock.update((st) => st.quit);
  console.log("pool after close: quit=" + String(afterQuit));

  try {
    await pooled.sendMail({
      from: "ann@example.com",
      to: "bob@example.com",
      subject: "After close",
      text: "should fail",
    });
    console.log("send after close: unexpected ok");
  } catch (e) {
    if (e instanceof SmtpError) console.log("send after close:", e.code);
    else throw e;
  }

  // 7. Rate limiting
  const mockRate = await startMock();
  const rated = createTransport({
    host: "127.0.0.1",
    port: mockRate.port,
    pool: true,
    rateLimit: 2,
    rateDelta: 120,
  });
  const startMs = Date.now();
  for (let i: i64 = 0; i < 3; i++) {
    await rated.sendMail({
      from: "ann@example.com",
      to: "bob@example.com",
      subject: "Rate " + String(i),
      text: "msg " + String(i),
    });
  }
  const elapsed = Date.now() - startMs;
  await rated.close();
  console.log("rate limit elapsed ok:", elapsed >= 100);
}
