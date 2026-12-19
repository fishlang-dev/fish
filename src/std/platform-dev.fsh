declare function fishdev_listen(hostname: Ptr<u8>, port: i64): void;
declare function fishdev_next(): i64;
declare function fishdev_request(job: i64): Ptr<u8>;
declare function fishdev_reply(job: i64, bytes: Ptr<u8>, length: i64): void;
type __DevRequest = {
  method: string;
  url: string;
  headers: string[][];
  body: string;
};
function __platformServes(): boolean {
  return true;
}
function __devRequest(text: string): Request throws JsonError | TypeError {
  const asked = JSON.parse<__DevRequest>(text);
  let headers = new Headers();
  for (const pair of asked.headers)
    if (pair.length === 2) headers.append(pair[0]!.clone(), pair[1]!.clone());
  const body = u8.fromBase64(asked.body);
  return new Request(asked.url, { method: asked.method, headers, body });
}
async function __devReply(res: Response): Promise<string> {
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
async function __devHandled(
  handler: ServeHandler,
  req: Request,
): Promise<Response> {
  return await handler(req);
}
async function __devAnswer(job: i64, handler: ServeHandler): Promise<void> {
  let reply = '{"status":500,"headers":[],"body":""}';
  try {
    const req = __devRequest(unsafe { fromCString(fishdev_request(job)) });
    // The handler runs as a task of its own, as under serve, so a panic in it ends only that task
    // and its request is answered with the 500.
    const res = await spawn(__devHandled(handler, req)).join();
    reply = await __devReply(res);
  } catch (e) {
    console.error("fishc dev: a request couldn't be answered: " + e.message);
  }
  const bytes = new TextEncoder().encode(reply);
  unsafe {
    fishdev_reply(job, ptrOf(bytes[0]), bytes.length as i64);
  }
}
// cString can't be used inside an async function, so the C calls taking one are made here.
function __devListen(hostname: string, port: i64): void {
  unsafe {
    fishdev_listen(cString(hostname), port);
  }
}
async function __platformServe(
  options: Ref<ServeOptions>,
  handler: ServeHandler,
): Promise<void> {
  let hostname = "0.0.0.0";
  const h = options.hostname;
  if (h !== null) hostname = h.clone();
  let port: i64 = 8000;
  const p = options.port;
  if (p !== null) port = p;
  __devListen(hostname, port);
  const boxed: ServeHandler = handler;
  while (true) {
    const job = await spawnBlocking(() => unsafe { fishdev_next() });
    spawn(__devAnswer(job, boxed.clone()));
  }
}
