// A small SMTP server for the test: EHLO with AUTH PLAIN and LOGIN, STARTTLS through a TLS
// listener, recipients containing "nobody" refused, and a transcript of what each session said.
type Options = { starttls: boolean; mechanisms: string };
type Server = { log: Lock<string[]>; options: Options; tlsPort: i64 };

// The port to connect to, and the log the server writes each command and message into.
export async function fakeSmtp(starttls: boolean, mechanisms: string, cert: string, key: string): Promise<{ port: i64; log: shared<{ lines: Lock<string[]> }> }> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  let tlsPort: i64 = 0;
  const lines: string[] = [];
  const log = shared({ lines: new Lock<string[]>(lines) });
  if (cert.length > 0) {
    const secure = await tls.listen("127.0.0.1", 0, { cert: cert, key: key });
    tlsPort = secure.port;
    spawn(acceptingTls(secure, log.clone(), mechanisms));
  }
  spawn(accepting(listener, log.clone(), starttls, mechanisms, tlsPort));
  return { port: port, log: log };
}

async function accepting(listener: TcpListener, log: shared<{ lines: Lock<string[]> }>, starttls: boolean, mechanisms: string, tlsPort: i64): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(session(conn, log.clone(), starttls, mechanisms, tlsPort));
    } catch (e) {
      return;
    }
  }
}

async function acceptingTls(listener: TlsListener, log: shared<{ lines: Lock<string[]> }>, mechanisms: string): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(dialogue(conn, log.clone(), false, mechanisms, 0, true));
    } catch (e) {
      return;
    }
  }
}

async function session(conn: TcpStream, log: shared<{ lines: Lock<string[]> }>, starttls: boolean, mechanisms: string, tlsPort: i64): Promise<void> {
  try {
    await conn.write(new TextEncoder().encode("220 fake ESMTP\r\n"));
  } catch (e) {
    return;
  }
  await dialogue(conn, log, starttls, mechanisms, tlsPort, false);
}

// Copies bytes one way until the reader ends.
async function pump(from: TcpStream, to: TcpStream): Promise<void> {
  try {
    while (true) {
      const got = await from.read(65536);
      if (got.length === 0) return;
      await to.write(got);
    }
  } catch (e) {
    return;
  }
}

async function nextLine(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string | null> throws IoError | AbortError {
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

function note(log: Ref<shared<{ lines: Lock<string[]> }>>, line: string): void {
  log.lines.update((l) => l.push(line));
}

function decoded(b64: string): string throws TypeError {
  return new TextDecoder().decode(u8.fromBase64(b64));
}

async function say(conn: Ref<TcpStream>, text: string): Promise<void> throws IoError | AbortError {
  await conn.write(new TextEncoder().encode(text + "\r\n"));
}

async function dialogue(conn: TcpStream, log: shared<{ lines: Lock<string[]> }>, starttls: boolean, mechanisms: string, tlsPort: i64, secure: boolean): Promise<void> {
  let buffer: u8[] = [];
  try {
    while (true) {
      const line = await nextLine(conn, buffer);
      if (line === null) return;
      const verb = line.split(" ")[0].toUpperCase();
      if (verb === "AUTH") {
        const words = line.split(" ");
        if (words[1] === "PLAIN") {
          const parts = decoded(words[2]).split("\u0000");
          note(log, (secure ? "tls " : "") + "AUTH PLAIN " + parts[1] + " " + parts[2]);
          await say(conn, parts[2] === "secret" ? "235 2.7.0 Authentication successful" : "535 5.7.8 Authentication credentials invalid");
        } else {
          await say(conn, "334 VXNlcm5hbWU6");
          const user = await nextLine(conn, buffer);
          await say(conn, "334 UGFzc3dvcmQ6");
          const pass = await nextLine(conn, buffer);
          const u = decoded(user ?? "");
          const p = decoded(pass ?? "");
          note(log, (secure ? "tls " : "") + "AUTH LOGIN " + u + " " + p);
          await say(conn, p === "secret" ? "235 2.7.0 Authentication successful" : "535 5.7.8 Authentication credentials invalid");
        }
        continue;
      }
      note(log, (secure ? "tls " : "") + line);
      if (verb === "EHLO") {
        let lines: string[] = ["250-fake greets you"];
        if (starttls && !secure) lines.push("250-STARTTLS");
        if (mechanisms.length > 0) lines.push("250-AUTH " + mechanisms);
        lines.push("250 8BITMIME");
        await say(conn, lines.join("\r\n"));
      } else if (verb === "STARTTLS") {
        await say(conn, "220 2.0.0 Ready to start TLS");
        // The TLS listener speaks TLS as the server; the client's bytes go to it from here.
        const inner = await TcpStream.connect("127.0.0.1", tlsPort);
        spawn(pump(conn.clone(), inner.clone()));
        spawn(pump(inner, conn));
        return;
      } else if (verb === "MAIL") {
        await say(conn, "250 2.1.0 Ok");
      } else if (verb === "RCPT") {
        await say(conn, line.includes("nobody") ? "550 5.1.1 No such user" : "250 2.1.5 Ok");
      } else if (verb === "DATA") {
        await say(conn, "354 End data with <CR><LF>.<CR><LF>");
        while (true) {
          const body = await nextLine(conn, buffer);
          if (body === null) return;
          if (body === ".") break;
          note(log, "|" + body);
        }
        await say(conn, "250 2.0.0 Ok: queued as 1");
      } else if (verb === "QUIT") {
        await say(conn, "221 2.0.0 Bye");
        return;
      } else {
        await say(conn, "502 5.5.2 Command not recognized");
      }
    }
  } catch (e) {
    return;
  }
}
