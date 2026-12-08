// Text utilities, imported as std:text: international domain names, slugs, HTML escaping, string
// distance, wrapping and case conversion.

// A domain as a URL's host holds it, each label outside ASCII as Punycode behind "xn--", or ""
// when it can't be a host, as node:url's domainToASCII gives it.
export function domainToASCII(domain: string): string {
  return __urlDomainAscii(domain);
}

// A domain with each "xn--" label decoded from Punycode, or "" when it can't be a host, as
// node:url's domainToUnicode gives it.
export function domainToUnicode(domain: string): string {
  return __urlDomainUnicode(domain);
}
