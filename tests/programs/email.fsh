// case: email_render
// expect: <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd"><html lang="en" dir="ltr"><head><meta content="text/html; charset=UTF-8" http-equiv="Content-Type"/><meta name="x-apple-disable-message-reformatting"/><title>Welcome</title></head><body style="background-color:#ffffff"><div style="display:none;overflow:hidden;line-height:1px;opacity:0;max-height:0;max-width:0" data-skip-in-text="true">Confirm your address, Ada &lt;3</div><table align="center" width="100%" border="0" cellpadding="0" cellspacing="0" role="presentation" style="max-width:37.5em"><tbody><tr style="width:100%"><td><h1>Welcome aboard</h1><p style="font-size:14px;line-height:24px;margin:16px 0">Hi Ada &lt;3, thanks for signing up &amp; welcome.</p><a href="https://example.com/c?a=1&amp;b=2" target="_blank" style="line-height:100%;text-decoration:none;display:inline-block;max-width:100%;mso-padding-alt:0px;padding:12px 20px;background-color:#000;color:#fff"><span style="max-width:100%;display:inline-block;line-height:120%">Confirm email</span></a><hr style="width:100%;border:none;border-top:1px solid #eaeaea"/><table align="center" width="100%" border="0" cellpadding="0" cellspacing="0" role="presentation"><tbody style="width:100%"><tr style="width:100%"><td>Left</td><td>Right</td></tr></tbody></table><p style="font-size:12px;line-height:24px;margin:0">Questions? <a href="https://example.com/help" target="_blank" style="color:#067df7;text-decoration-line:none">Get help</a></p><img alt="Logo" src="https://example.com/logo.png" width="64" height="64" style="display:block;outline:none;border:none;text-decoration:none"/></td></tr></tbody></table></body></html>
// expect: WELCOME ABOARD||Hi Ada <3, thanks for signing up & welcome.||Confirm email [https://example.com/c?a=1&b=2]||---||Left Right||Questions? Get help [https://example.com/help]
import { Email, Head, Preview, Body, Container, Row, Column, Heading, Text, Link, Button, Img, Hr, renderEmail } from "std:email";

function main() {
  const name = "Ada <3";
  const url = "https://example.com/c?a=1&b=2";
  const mail = renderEmail(<Email>
    <Head title="Welcome" />
    <Body style={{ backgroundColor: "#ffffff" }}>
      <Preview>Confirm your address, {name}</Preview>
      <Container>
        <Heading>Welcome aboard</Heading>
        <Text>Hi {name}, thanks for signing up &amp; welcome.</Text>
        <Button href={url} style={{ padding: "12px 20px", backgroundColor: "#000", color: "#fff" }}>Confirm email</Button>
        <Hr />
        <Row><Column>Left</Column><Column>Right</Column></Row>
        <Text style={{ fontSize: "12px", margin: "0" }}>Questions? <Link href="https://example.com/help">Get help</Link></Text>
        <Img src="https://example.com/logo.png" alt="Logo" width={64} height={64} />
      </Container>
    </Body>
  </Email>);
  console.log(mail.html);
  console.log(mail.text.split("\n").join("|"));
}
// case: email_components
// expect: RECEIPT FOR ORDER 42||2 x tea 7||1 x cake 4||Track it at https://example.com/t/42
import { Email, Body, Container, Section, Heading, Text, Link, renderEmail } from "std:email";

type Line = { item: string; count: i64; price: i64 };

function Item(props: { line: Line }): Html {
  return <Text>{props.line.count} x {props.line.item} {props.line.price}</Text>;
}

function Receipt(props: { order: i64; lines: Line[] }): Html {
  let items: Html[] = [];
  for (const l of props.lines) items.push(<Item line={l.clone()} />);
  const track = "https://example.com/t/" + props.order;
  return <Email>
    <Body>
      <Container>
        <Heading as="h2">Receipt for order {props.order}</Heading>
        <Section>{items}</Section>
        <Text>Track it at <Link href={track}>{track}</Link></Text>
      </Container>
    </Body>
  </Email>;
}

function main() {
  const mail = renderEmail(<Receipt order={42} lines={[{ item: "tea", count: 2, price: 7 }, { item: "cake", count: 1, price: 4 }]} />);
  console.log(mail.text.split("\n").join("|"));
}
// case: email_plain_text
// expect: TITLE||One & two < three|line two||a b [https://x.test/?q=1] top
import { plainText } from "std:email";

function main() {
  console.log(plainText(`<html><head><style>p { color: red }</style><title>t</title></head><body>
    <h3>Title</h3>
    <p>One &amp; two &lt;   three<br>line two</p>
    <img src="x.png" alt="x">
    <p><a href="https://x.test/?q=1">a   b</a> <a href="#top">top</a></p>
  </body></html>`).split("\n").join("|"));
}
// case: email_heading_level
// panic: a Heading is h1 to h6, not 'h7'
import { Heading } from "std:email";

function main() {
  const h = <Heading as="h7">x</Heading>;
  console.log(h.toString());
}
