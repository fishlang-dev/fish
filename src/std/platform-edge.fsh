type __EdgeRequest = {
  method: string;
  url: string;
  headers: string[][];
  body: string;
};
function __platformServes(): boolean {
  return true;
}
async function __edgeReply(res: Response): Promise<string> {
  const bytes = await res.bytes();
  let out = '{"status":' + String(res.status) + ',"headers":[';
  for (let i: usize = 0; i < res.headers.names.length; i++) {
    if (i > 0) out += ",";
    out +=
      "[" +
      JSON.stringify(res.headers.names[i]!) +
      "," +
      JSON.stringify(res.headers.__values[i]!) +
      "]";
  }
  return out + '],"body":' + JSON.stringify(bytes.toBase64()) + "}";
}
function __edgeRequest(text: string): Request throws JsonError | TypeError {
  const asked = JSON.parse<__EdgeRequest>(text);
  let headers = new Headers();
  for (const pair of asked.headers)
    if (pair.length === 2) headers.append(pair[0]!.clone(), pair[1]!.clone());
  const body = u8.fromBase64(asked.body);
  return new Request(asked.url, { method: asked.method, headers, body });
}
async function __platformServe(
  _options: Ref<ServeOptions>,
  handler: ServeHandler,
): Promise<void> {
  let input: u8[] = [];
  const given = __stdinTake(1);
  if (given !== null) input = given;
  let reply = '{"status":400,"headers":[],"body":""}';
  try {
    const req = __edgeRequest(new TextDecoder().decode(input));
    const res = await handler(req);
    reply = await __edgeReply(res);
  } catch (_e) {}
  console.log(reply);
}
