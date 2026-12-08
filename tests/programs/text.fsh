// case: text_domain_to_ascii
// expect: xn--espaol-zwa.com xn--bcher-kva.example xn--wgv71a.jp "" "" xn--ls8h.la
// expect: español.com мойдомен.рф go.com ""
// Domains as a URL's host holds them, each label outside ASCII as Punycode, and back; one that
// can't be a host is "", as node:url gives it.
import { domainToASCII, domainToUnicode } from "std:text";
function main() {
  console.log(domainToASCII("español.com"), domainToASCII("Bücher.EXAMPLE"), domainToASCII("日本。jp"), JSON.stringify(domainToASCII("xn--iñvalid.com")), JSON.stringify(domainToASCII("a b")), domainToASCII("💩.la"));
  console.log(domainToUnicode("xn--espaol-zwa.com"), domainToUnicode("xn--d1acklchcc.xn--p1ai"), domainToUnicode("Ｇｏ.com"), JSON.stringify(domainToUnicode("xn--")));
}
// case: text_domain_node_url
// expect: xn--espaol-zwa.com español.com
// node:url's names for the same functions.
import { domainToASCII, domainToUnicode } from "node:url";
function main() {
  console.log(domainToASCII("español.com"), domainToUnicode("xn--espaol-zwa.com"));
}
