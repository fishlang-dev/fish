// A request's path, read with the parser's path rules from its URL as the server writes it:
// "http://" or "https://", a Host header the server checked, and a target starting with '/'.
function __urlRequestPath(url: string): string {
  const input = __urlInput(url);
  let p: i64 = url.startsWith("https:") ? 8 : 7;
  while (p < (input.length as i64) && input[p as usize] !== 47) p++;
  let record = __urlEmpty();
  record.scheme = "http";
  const begun: u8[] = [];
  __urlReadPath(input, p + 1, record, begun, true);
  return __urlPathText(record);
}

// A program naming CookieJar gets the URL library's __jarUrl instead, so nothing calls this one.
function __jarUrl(
  _url: string,
): { host: string; path: string; secure: boolean } | null {
  return null;
}
