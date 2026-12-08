// expect: accepted: bob@example.com,carol@example.com rejected: nobody@example.com
// expect: response: 250 2.0.0 Ok: queued as 1 envelope: ann@example.com bob@example.com,nobody@example.com,carol@example.com
// expect: id: true
// expect: EHLO client.test
// expect: AUTH PLAIN ann secret
// expect: MAIL FROM:<ann@example.com>
// expect: RCPT TO:<bob@example.com>
// expect: RCPT TO:<nobody@example.com>
// expect: RCPT TO:<carol@example.com>
// expect: DATA
// expect: |From: "Ann" <ann@example.com>
// expect: |To: bob@example.com, nobody@example.com
// expect: |Subject: Hi
// expect: |Message-ID: ID
// expect: |Date: DATE
// expect: |MIME-Version: 1.0
// expect: |Content-Type: text/plain; charset=utf-8
// expect: |Content-Transfer-Encoding: 7bit
// expect: |
// expect: |Hello
// expect: |..dot line
// expect: |bye
// expect: QUIT
// expect: EHLO client.test
// expect: AUTH LOGIN ann secret
// expect: MAIL FROM:<ann@example.com>
// expect: RCPT TO:<bob@example.com>
// expect: RCPT TO:<carol@example.com>
// expect: DATA
// expect: |From: ann@example.com
// expect: |To: "Bob" <bob@example.com>, "Smith, Carol" <carol@example.com>
// expect: |Subject: =?UTF-8?B?R3LDvMOfZQ==?=
// expect: |Message-ID: ID
// expect: |Date: DATE
// expect: |MIME-Version: 1.0
// expect: |Content-Type: multipart/alternative; boundary="--_fish_B"
// expect: |
// expect: |----_fish_B
// expect: |Content-Type: text/plain; charset=utf-8
// expect: |Content-Transfer-Encoding: 7bit
// expect: |
// expect: |plain
// expect: |----_fish_B
// expect: |Content-Type: text/html; charset=utf-8
// expect: |Content-Transfer-Encoding: base64
// expect: |
// expect: |PHA+aMOpbGxvPC9wPg==
// expect: |----_fish_B--
// expect: QUIT
// expect: starttls: 250 2.0.0 Ok: queued as 1
// expect: EHLO client.test
// expect: STARTTLS
// expect: tls EHLO client.test
// expect: tls AUTH PLAIN ann secret
// expect: tls MAIL FROM:<ann@example.com>
// expect: tls RCPT TO:<bob@example.com>
// expect: tls DATA
// expect: |From: ann@example.com
// expect: |To: bob@example.com
// expect: |Message-ID: ID
// expect: |Date: DATE
// expect: |MIME-Version: 1.0
// expect: |Content-Type: text/plain; charset=utf-8
// expect: |Content-Transfer-Encoding: 7bit
// expect: |
// expect: |over TLS
// expect: tls QUIT
// expect: EAUTH 535 the SMTP server refused AUTH PLAIN: 535 5.7.8 Authentication credentials invalid
// expect: ETLS 0 the SMTP server doesn't offer STARTTLS, which requireTLS asks for
// expect: EENVELOPE 550 the SMTP server refused every recipient: 550 5.1.1 No such user
// expect: EENVELOPE 0 an email needs a recipient in to, cc or bcc
// expect: TypeError: an email's subject can't hold a line break
// expect: TypeError: 'not an address' isn't an email address, as 'a@example.com' or 'Name <a@example.com>'
// expect: TypeError: an SMTP port is 1 to 65535, not 70000
// std:smtp against a small SMTP server in fake.fsh: the envelope and the message as sent, AUTH
// PLAIN and LOGIN, STARTTLS with the test certificates in tests/fixtures/tls, and each refusal as
// an SmtpError with Nodemailer's code.
import { readFileSync } from "node:fs";
import { createTransport, SmtpError, type MailOptions, type TransportOptions } from "std:smtp";
import { fakeSmtp } from "./fake.fsh";

// The server's log since the last call, with what changes each run replaced.
function drained(log: Ref<shared<{ lines: Lock<string[]> }>>): void {
  const lines = log.lines.update((l) => l.splice(0));
  for (const line of lines) {
    if (line.startsWith("|Date: ")) console.log("|Date: DATE");
    else if (line.startsWith("|Message-ID: ")) console.log("|Message-ID: ID");
    else console.log(line.replace(/_fish_[0-9a-f-]{36}/g, "_fish_B"));
  }
}

async function refusal(options: TransportOptions, message: MailOptions): Promise<void> throws IoError | AbortError {
  try {
    const t = createTransport(options);
    await t.sendMail(message);
    console.log("sent");
  } catch (e) {
    if (e instanceof SmtpError) console.log(e.code, e.responseCode, e.message);
    else if (e instanceof TypeError) console.log("TypeError:", e.message);
    else throw e;
  }
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | SmtpError {
  const dir = "tests/fixtures/tls/";
  const plain = await fakeSmtp(false, "PLAIN LOGIN", "", "");
  const t = createTransport({ host: "127.0.0.1", port: plain.port, name: "client.test", auth: { user: "ann", pass: "secret" } });
  const info = await t.sendMail({ from: "Ann <ann@example.com>", to: ["bob@example.com", "nobody@example.com"], bcc: "carol@example.com", subject: "Hi", text: "Hello\n.dot line\nbye" });
  console.log("accepted:", info.accepted.join(","), "rejected:", info.rejected.join(","));
  console.log("response:", info.response, "envelope:", info.envelope.from, info.envelope.to.join(","));
  console.log("id:", info.messageId.endsWith("@example.com>"));
  drained(plain.log);

  const login = await fakeSmtp(false, "LOGIN", "", "");
  const l = createTransport({ host: "127.0.0.1", port: login.port, name: "client.test", auth: { user: "ann", pass: "secret" } });
  await l.sendMail({ from: "ann@example.com", to: "Bob <bob@example.com>, \"Smith, Carol\" <carol@example.com>", subject: "Grüße", text: "plain", html: "<p>héllo</p>" });
  drained(login.log);

  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  const starttls = await fakeSmtp(true, "PLAIN", keys.cert, keys.key);
  const s = createTransport({ host: "127.0.0.1", port: starttls.port, name: "client.test", requireTLS: true, tls: { ca: readFileSync(dir + "ca.pem", "utf8"), servername: "localhost" }, auth: { user: "ann", pass: "secret" } });
  const sent = await s.sendMail({ from: "ann@example.com", to: "bob@example.com", text: "over TLS" });
  console.log("starttls:", sent.response);
  drained(starttls.log);

  const base: TransportOptions = { host: "127.0.0.1", port: plain.port, name: "client.test", auth: { user: "ann", pass: "wrong" } };
  await refusal(base, { from: "ann@example.com", to: "bob@example.com" });
  await refusal({ host: "127.0.0.1", port: plain.port, requireTLS: true }, { from: "ann@example.com", to: "bob@example.com" });
  await refusal({ host: "127.0.0.1", port: plain.port }, { from: "ann@example.com", to: "nobody@example.com" });
  await refusal({ host: "127.0.0.1", port: plain.port }, { from: "ann@example.com" });
  await refusal({ host: "127.0.0.1", port: plain.port }, { from: "ann@example.com", to: "bob@example.com", subject: "Hi\r\nBcc: eve@example.com" });
  await refusal({ host: "127.0.0.1", port: plain.port }, { from: "ann@example.com", to: "not an address" });
  await refusal({ host: "127.0.0.1", port: 70000 }, { from: "ann@example.com", to: "bob@example.com" });
  plain.log.lines.update((l) => l.splice(0));
}
