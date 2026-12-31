// Unit tests for email attachments in std:smtp and cid: images in std:email.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  compose,
  stuffed,
  type Attachment,
  type MailOptions,
} from "../../src/std/modules/smtp-mime.fsh";
import {
  Body,
  Container,
  Email,
  Img,
  Text,
  renderEmail,
} from "../../src/std/modules/email.fsh";
import { removed, same, scratch } from "./support.fsh";

function boundaryOf(raw: string, subtype: string): string {
  const needle = 'Content-Type: multipart/' + subtype + '; boundary="';
  const at = raw.indexOf(needle);
  assert(at >= 0, "missing multipart/" + subtype + " header in:\n" + raw);
  const from = at + (needle.length as i64);
  const end = raw.indexOf('"', from);
  assert(end > from, "unterminated boundary for multipart/" + subtype);
  return raw.slice(from, end);
}

function mustCompose(mail: MailOptions, id: string): string {
  try {
    return compose(mail, id);
  } catch (e) {
    assert(false, "unexpected compose error: " + e.name + ": " + e.message);
    return "";
  }
}

test("regular attachments from Uint8Array bytes, string, and file path", () => {
  const dir = scratch("fish-email-att-");
  const filePath = join(dir, "notes.txt");
  const fileBody = "hello from disk\nsecond line";
  try {
    writeFileSync(filePath, fileBody);
  } catch (e) {
    assert(false, "writeFileSync failed: " + e.message);
  }

  // Build > 60 bytes so base64 wraps across multiple 76-char lines.
  let binBytes: u8[] = [];
  for (let i: i64 = 0; i < 90; i++) binBytes.push(((i * 7) % 256) as u8);

  const raw = mustCompose(
    {
      from: "sender@example.com",
      to: "rcpt@example.com",
      subject: "Files attached",
      text: "See attached files.",
      attachments: [
        {
          filename: "blob.bin",
          content: binBytes.clone(),
          contentType: "application/octet-stream",
        },
        {
          path: filePath,
        },
        {
          filename: "data.json",
          content: '{"ok":true}',
        },
      ],
    },
    "<msg-1@example.com>",
  );

  const mixed = boundaryOf(raw, "mixed");
  assert(raw.includes("--" + mixed + "\r\n"), "mixed opening boundary");
  assert(raw.includes("--" + mixed + "--"), "mixed closing boundary");

  // Binary attachment checks
  assert(
    raw.includes(
      'Content-Type: application/octet-stream\r\nContent-Disposition: attachment; filename="blob.bin"\r\nContent-Transfer-Encoding: base64\r\n',
    ),
    "binary attachment headers",
  );
  const expectedB64 = binBytes.toBase64();
  assert(expectedB64.length > 76, "binary base64 should exceed 76 chars");
  const firstLine = expectedB64.slice(0, 76);
  const secondLine = expectedB64.slice(76);
  assert(
    raw.includes(firstLine + "\r\n" + secondLine),
    "base64 payload wrapped at 76 chars per CRLF line",
  );

  // File path attachment checks (basename + inferred text/plain)
  assert(
    raw.includes(
      'Content-Type: text/plain\r\nContent-Disposition: attachment; filename="notes.txt"\r\nContent-Transfer-Encoding: base64\r\n',
    ),
    "path attachment headers",
  );
  assert(
    raw.includes(new TextEncoder().encode(fileBody).toBase64()),
    "file attachment payload",
  );

  // String content attachment checks (inferred application/json)
  assert(
    raw.includes(
      'Content-Type: application/json\r\nContent-Disposition: attachment; filename="data.json"\r\nContent-Transfer-Encoding: base64\r\n',
    ),
    "json attachment headers",
  );
  assert(
    raw.includes(new TextEncoder().encode('{"ok":true}').toBase64()),
    "json attachment payload",
  );

  // Dot-stuffing preserves attachment framing and terminates with CRLF.CRLF
  const data = stuffed(raw);
  assert(data.endsWith("\r\n.\r\n"), "stuffed message ends with DATA terminator");

  removed(dir);
});

test("non-ASCII Unicode filenames and special characters use RFC 2231 with safe ASCII fallback", () => {
  const raw = mustCompose(
    {
      from: "sender@example.com",
      to: "rcpt@example.com",
      subject: "Unicode filenames",
      text: "Attached.",
      attachments: [
        { filename: "請求書.pdf", content: "pdf-bytes" },
        { filename: "café résumé.txt", content: "accented" },
        { filename: "photo 🌍.png", content: "png-bytes" },
        { filename: 'evil"; injected=1.txt', content: "safe" },
      ],
    },
    "<msg-2@example.com>",
  );

  // Japanese filename
  assert(
    raw.includes(
      "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"___.pdf\"; filename*=UTF-8''%E8%AB%8B%E6%B1%82%E6%9B%B8.pdf\r\n",
    ),
    "Japanese RFC 2231 filename",
  );

  // Accented Latin filename
  assert(
    raw.includes(
      "Content-Type: text/plain\r\nContent-Disposition: attachment; filename=\"caf_ r_sum_.txt\"; filename*=UTF-8''caf%C3%A9%20r%C3%A9sum%C3%A9.txt\r\n",
    ),
    "Accented RFC 2231 filename",
  );

  // Emoji filename
  assert(
    raw.includes(
      "Content-Type: image/png\r\nContent-Disposition: attachment; filename=\"photo _.png\"; filename*=UTF-8''photo%20%F0%9F%8C%8D.png\r\n",
    ),
    "Emoji RFC 2231 filename",
  );

  // Quotes and semicolons cannot break out of filename parameter
  assert(
    raw.includes(
      "Content-Disposition: attachment; filename=\"evil__ injected=1.txt\"; filename*=UTF-8''evil%22%3B%20injected%3D1.txt\r\n",
    ),
    "Quoted/semicolon filename safely escaped",
  );
});

test("inline cid images with std:email Img and full mixed/related/alternative nesting", () => {
  const rendered = renderEmail(
    <Email>
      <Body>
        <Container>
          <Text>Welcome!</Text>
          <Img src="cid:logo@example.com" alt="Logo" width={64} height={64} />
          <Img cid="badge@example.com" alt="Badge" />
        </Container>
      </Body>
    </Email>,
  );
  assert(
    rendered.html.includes('src="cid:logo@example.com"'),
    "Img keeps cid: src verbatim",
  );
  assert(
    rendered.html.includes('src="cid:badge@example.com"'),
    "Img builds cid: src from cid prop",
  );

  const logoBytes: u8[] = [137 as u8, 80 as u8, 78 as u8, 71 as u8];
  const badgeBytes: u8[] = [71 as u8, 73 as u8, 70 as u8, 56 as u8];

  const raw = mustCompose(
    {
      from: "sender@example.com",
      to: "rcpt@example.com",
      subject: "Welcome with logo",
      text: rendered.text,
      html: rendered.html,
      attachments: [
        {
          filename: "logo.png",
          content: logoBytes.clone(),
          cid: "logo@example.com",
        },
        {
          filename: "badge.gif",
          content: badgeBytes.clone(),
          contentId: "badge@example.com",
        },
        {
          filename: "receipt.pdf",
          content: "%PDF-1.7",
        },
      ],
    },
    "<msg-3@example.com>",
  );

  const mixed = boundaryOf(raw, "mixed");
  const related = boundaryOf(raw, "related");
  const alternative = boundaryOf(raw, "alternative");

  assert(
    mixed !== related && related !== alternative && mixed !== alternative,
    "all multipart boundaries are distinct",
  );

  // Verify nesting order: mixed -> related -> alternative
  const mixedPos = raw.indexOf('multipart/mixed; boundary="' + mixed + '"');
  const relatedPos = raw.indexOf('multipart/related; boundary="' + related + '"');
  const altPos = raw.indexOf(
    'multipart/alternative; boundary="' + alternative + '"',
  );
  assert(
    mixedPos < relatedPos && relatedPos < altPos,
    "nesting order is mixed -> related -> alternative",
  );

  // Verify inline parts have Content-Disposition: inline and Content-ID: <...>
  assert(
    raw.includes(
      'Content-Type: image/png\r\nContent-Disposition: inline; filename="logo.png"\r\nContent-ID: <logo@example.com>\r\nContent-Transfer-Encoding: base64\r\n\r\n' +
        logoBytes.toBase64(),
    ),
    "inline logo part",
  );
  assert(
    raw.includes(
      'Content-Type: image/gif\r\nContent-Disposition: inline; filename="badge.gif"\r\nContent-ID: <badge@example.com>\r\nContent-Transfer-Encoding: base64\r\n\r\n' +
        badgeBytes.toBase64(),
    ),
    "inline badge part via contentId",
  );

  // Verify regular attachment sits after related closing boundary
  const relatedEndPos = raw.indexOf("--" + related + "--");
  const receiptPos = raw.indexOf('filename="receipt.pdf"');
  assert(
    relatedEndPos > 0 && receiptPos > relatedEndPos,
    "regular attachment is outside multipart/related and inside multipart/mixed",
  );
});

test("inline-only attachments wrap body in multipart/related without multipart/mixed", () => {
  const raw = mustCompose(
    {
      from: "sender@example.com",
      to: "rcpt@example.com",
      subject: "Inline only",
      html: '<img src="cid:hero"/>',
      attachments: [{ filename: "hero.png", content: "png", cid: "hero" }],
    },
    "<msg-4@example.com>",
  );

  assert(raw.includes("multipart/related"), "has multipart/related");
  assert(!raw.includes("multipart/mixed"), "no unnecessary multipart/mixed");
  assert(raw.includes("Content-ID: <hero>\r\n"), "has Content-ID");
});

test("header injection in filename, contentType, and cid is refused", () => {
  const cases: [string, Attachment][] = [
    ["filename with CRLF", { filename: "a.txt\r\nBcc: eve@example.com", content: "x" }],
    ["filename with LF", { filename: "a.txt\nX-Evil: 1", content: "x" }],
    ["filename with CR", { filename: "a.txt\rX-Evil: 1", content: "x" }],
    ["filename with NUL", { filename: "a\u0000.txt", content: "x" }],
    ["filename with control char", { filename: "a\x1f.txt", content: "x" }],
    ["contentType with CRLF", { filename: "a.txt", content: "x", contentType: "text/plain\r\nBcc: eve@example.com" }],
    ["contentType with LF", { filename: "a.txt", content: "x", contentType: "text/plain\nX-Evil: 1" }],
    ["contentType with NUL", { filename: "a.txt", content: "x", contentType: "text/plain\u0000" }],
    ["contentType invalid syntax", { filename: "a.txt", content: "x", contentType: "not-a-mime-type" }],
    ["cid with CRLF", { filename: "a.png", content: "x", cid: "img\r\nX-Evil: 1" }],
    ["cid with LF", { filename: "a.png", content: "x", cid: "img\nX-Evil: 1" }],
    ["cid with NUL", { filename: "a.png", content: "x", cid: "img\u00001" }],
    ["cid with angle brackets", { filename: "a.png", content: "x", cid: "<img@example.com>" }],
    ["cid with whitespace", { filename: "a.png", content: "x", cid: "img 1" }],
    ["empty cid", { filename: "a.png", content: "x", cid: "" }],
    ["contentId with CRLF", { filename: "a.png", content: "x", contentId: "img\r\nX-Evil: 1" }],
    ["missing content and path", { filename: "empty.txt" }],
  ];

  let refusedCount: i64 = 0;
  for (const [label, att] of cases) {
    let threw = false;
    try {
      const mail: MailOptions = {
        from: "sender@example.com",
        to: "rcpt@example.com",
        subject: "Injection test",
        text: "hi",
        attachments: [att.clone()],
      };
      compose(mail, "<msg-inj@example.com>");
    } catch (e) {
      threw = e instanceof TypeError;
      assert(
        threw,
        label + ": expected TypeError, got " + e.name + ": " + e.message,
      );
    }
    assert(threw, label + ": expected compose to throw TypeError");
    refusedCount++;
  }
  same(String(refusedCount), String(cases.length), "all injection cases refused");
});
