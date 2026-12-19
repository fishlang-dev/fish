// std:smtp with secure: true speaks TLS from the connection's start, as port 465 does, against a
// server built on tls.listen with the test certificates.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { readFileSync } from "node:fs";
import { createTransport } from "std:smtp";

async function answering(conn: TcpStream): Promise<void> throws IoError | AbortError {
  await conn.write(new TextEncoder().encode("220 tls greets you\\r\\n"));
  let seen = "";
  let inData = false;
  while (true) {
    const got = await conn.read(65536);
    if (got.length === 0) return;
    seen += new TextDecoder().decode(got);
    while (true) {
      const end = inData ? seen.indexOf("\\r\\n.\\r\\n") : seen.indexOf("\\r\\n");
      if (end < 0) break;
      const line = seen.slice(0, end);
      seen = seen.slice(end + (inData ? 5 : 2));
      let reply = "250 ok";
      if (inData) {
        inData = false;
        reply = "250 queued";
      } else {
        console.log("server:", line.split(" ")[0]);
        if (line === "DATA") {
          inData = true;
          reply = "354 go on";
        } else if (line === "QUIT") reply = "221 bye";
      }
      await conn.write(new TextEncoder().encode(reply + "\\r\\n"));
    }
  }
}

async function serving(listener: TlsListener): Promise<void> {
  try {
    const conn = await listener.accept();
    await answering(conn);
  } catch (e) {}
}

async function main(): Promise<void> throws IoError | AbortError | TypeError {
  const dir = "../fixtures/tls/";
  const listener = await tls.listen("127.0.0.1", 0, { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") });
  const port = listener.port;
  spawn(serving(listener));
  const t = createTransport({ host: "127.0.0.1", port: port, secure: true, name: "client.test", tls: { ca: readFileSync(dir + "ca.pem", "utf8"), servername: "localhost" } });
  try {
    const info = await t.sendMail({ from: "ann@example.com", to: "bob@example.com", text: "hi" });
    console.log("sent:", info.response);
  } catch (e) {
    console.log("failed:", e.message);
  }
}
`;

test(
  "std:smtp's secure transport speaks TLS from the start",
  () => {
    const dir = scratch("fish-smtp-");
    const out = built(dir, "main", PROGRAM);
    const ran = spawnSync(out, []);
    same(
      text(ran.stdout),
      "server: EHLO\nserver: MAIL\nserver: RCPT\nserver: DATA\nserver: QUIT\nsent: 250 queued\n",
      "stdout",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);
