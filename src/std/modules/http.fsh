import { shutdown } from "std:process";

// Node's http server, on serve: createServer's listener is called with each request and its
// response, and the response is answered once the listener, or a task it started, calls end().
// ponytail: writes are buffered until end(), so a response can't stream; a streamed Response body
// fed by write() if a ported server needs it.

// url is the request's path and query, as Node gives it; headers' names are lowercase, a repeated
// one's values joined with ", ".
export type IncomingMessage = {
  method: string;
  url: string;
  headers: Record<string, string>;
  httpVersion: string;
};
export type RequestListener = (
  req: IncomingMessage,
  res: ServerResponse,
) => void;
// A listener that awaits: createServer given an async function written in place is linked to
// createServerAsync, which takes one.
export type AsyncRequestListener = (
  req: IncomingMessage,
  res: ServerResponse,
) => Promise<void>;
export type OutgoingHttpHeaders = Record<string, string | i64>;
export type ServerListenOptions = {
  port?: i64;
  host?: string;
  signal?: AbortSignal;
};
export type AddressInfo = { address: string; family: string; port: i64 };

type __httpReply = {
  status: i64;
  names: string[];
  values: string[][];
  body: u8[];
  ended: boolean;
};
type __httpState = shared<{ reply: Lock<__httpReply>; done: Channel<boolean> }>;
type __httpLive = shared<{
  stopper: AbortController;
  port: Atomic<i64>;
  host: Lock<string[]>;
}>;

// A response's state is shared behind a lock, so its methods borrow it read-only and a task the
// listener starts can hold a copy and end it later.
export class ServerResponse {
  #state: __httpState;

  constructor(state: __httpState) {
    this.#state = state;
  }

  // Replaces any value the header had; an array is sent as one header line per value.
  setHeader(name: string, value: string | i64 | string[]): void {
    let values: string[] = [];
    if (typeof value === "string") values.push(value);
    else if (Array.isArray(value)) values = value;
    else values.push(String(value));
    this.#state.reply.update((r) => {
      __httpSet(r, name.clone(), values.clone());
    });
  }

  // Its headers join those setHeader set, replacing any of the same name.
  // ponytail: writeHead(status, statusMessage, headers) isn't taken, as an object literal can't
  // fit a union of string and Record yet; the status's standard reason is sent.
  writeHead(statusCode: i64, headers?: OutgoingHttpHeaders): void {
    let given: [string, string][] = [];
    if (headers !== null)
      for (const [k, v] of Object.entries(headers))
        given.push([k, typeof v === "string" ? v : String(v)]);
    this.#state.reply.update((r) => {
      r.status = statusCode;
      for (const pair of given)
        __httpSet(r, pair[0].clone(), [pair[1].clone()]);
    });
  }

  // Adds to the body; false once the response has ended, as nothing more is sent.
  write(chunk: string | u8[]): boolean {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    return this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      for (const b of bytes) r.body.push(b);
      return true;
    });
  }

  // Adds a last chunk, if given, and answers the request; a second end() does nothing.
  end(chunk?: string | u8[]): void {
    let bytes: u8[] = [];
    if (typeof chunk === "string") bytes = new TextEncoder().encode(chunk);
    else if (chunk !== null) bytes = chunk;
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      for (const b of bytes) r.body.push(b);
      r.ended = true;
      return true;
    });
    if (first) this.#state.done.close();
  }
}

function __httpSet(r: Mut<__httpReply>, name: string, values: string[]): void {
  const key = name.toLowerCase();
  for (let i: usize = 0; i < r.names.length; i++) {
    if (r.names[i].toLowerCase() === key) {
      r.names[i] = name;
      r.values[i] = values;
      return;
    }
  }
  r.names.push(name);
  r.values.push(values);
}

export class Server {
  #listener: AsyncRequestListener;
  #live: __httpLive;

  constructor(listener: AsyncRequestListener) {
    this.#listener = listener;
    this.#live = shared({
      stopper: new AbortController(),
      port: new Atomic(0),
      host: new Lock<string[]>([]),
    });
  }

  // Serves until close(), the options' signal, or the first SIGINT or SIGTERM, and settles once
  // the server has stopped, as Node's process runs while it listens. The callback runs once it
  // listens, given what address() then gives. Port 0, the default, picks a free one, which address() gives; host defaults to
  // 0.0.0.0.
  async listen(
    port: i64 | ServerListenOptions,
    callback?: (address: AddressInfo) => void,
  ): Promise<void> throws IoError {
    let options: ServerListenOptions = {};
    if (typeof port === "number") options.port = port;
    else options = port;
    const host = options.host ?? "0.0.0.0";
    const live = this.#live.clone();
    live.host.update((h) => {
      h.pop();
      h.push(host.clone());
    });
    const told = live.clone();
    const ready = callback;
    const listener = this.#listener.clone();
    const stop = AbortSignal.any([
      options.signal ?? shutdown(),
      live.stopper.signal,
    ]);
    const server = await serve(
      {
        port: options.port ?? 0,
        hostname: host.clone(),
        signal: stop,
        onListen: (info: ServeInfo) => {
          told.port.store(info.port);
          if (ready !== null)
            ready({
              address: host.clone(),
              family: __httpFamily(host),
              port: info.port,
            });
        },
      },
      async (req: Request) => {
        const res = await __httpAnswer(listener.clone(), req);
        return res;
      },
    );
    await server.finished;
  }

  // Stops accepting; requests in flight are answered, and listen settles once they are.
  close(): void {
    this.#live.stopper.abort();
  }

  // Where the server listens, once it does: port is 0 before then.
  address(): AddressInfo {
    const host = this.#live.host.update((h): string =>
      h.length === 0 ? "0.0.0.0" : h[0].clone(),
    );
    return {
      address: host.clone(),
      family: __httpFamily(host),
      port: this.#live.port.load(),
    };
  }
}

function __httpFamily(host: Ref<string>): string {
  return host.includes(":") ? "IPv6" : "IPv4";
}

export function createServer(listener: RequestListener): Server {
  return new Server(async (req: IncomingMessage, res: ServerResponse) => {
    listener(req, res);
  });
}

export function createServerAsync(listener: AsyncRequestListener): Server {
  return new Server(listener);
}

async function __httpAnswer(
  listener: AsyncRequestListener,
  req: Request,
): Promise<Response> {
  const scheme = req.url.indexOf("://");
  const slash = scheme < 0 ? -1 : req.url.indexOf("/", scheme + 3);
  let headers: Record<string, string> = {};
  for (const name of req.headers.names)
    headers[name.clone()] = req.headers.get(name) ?? "";
  const message: IncomingMessage = {
    method: req.method.clone(),
    url: slash < 0 ? "/" : req.url.slice(slash),
    headers: headers,
    httpVersion: "1.1",
  };
  const done = new Channel<boolean>(1);
  const state: __httpState = shared({
    reply: new Lock<__httpReply>({
      status: 200,
      names: [],
      values: [],
      body: [],
      ended: false,
    }),
    done: done.clone(),
  });
  await listener(message, new ServerResponse(state.clone()));
  await done.receive();
  return state.reply.update((r): Response => {
    let out = new Headers();
    for (let i: usize = 0; i < r.names.length; i++)
      for (const v of r.values[i]) out.append(r.names[i].clone(), v.clone());
    return new Response(r.body.clone(), { status: r.status, headers: out });
  });
}
