// Starts TLS as the client on a connected stream and finishes the handshake, so a server whose
// certificate doesn't verify fails here: an empty write sends nothing past the handshake.
async function __tlsClient(
  conn: Ref<TcpStream>,
  serverName: string,
  ca: string,
  signal: AbortSignal,
): Promise<void> throws IoError | AbortError {
  await __tlsClientOffering(conn, serverName, ca, "", signal);
}

// __tlsClient offering ALPN the protocols named, as "h2,http/1.1", and giving the one the server
// chose, or an empty string.
async function __tlsClientOffering(
  conn: Ref<TcpStream>,
  serverName: string,
  ca: string,
  alpn: string,
  signal: AbortSignal,
): Promise<string> throws IoError | AbortError {
  const why = conn.startTls(serverName, ca, alpn);
  if (why.length > 0) throw new IoError(why);
  await conn.write([], signal);
  return conn.protocol();
}

// A TCP listener whose connections speak TLS as the server, from tls.listen, or serve's own. Its
// clones share it, so one can reload the certificate while another accepts.
class TlsListener {
  #held: shared<{ listener: TcpListener }>;

  constructor(held: shared<{ listener: TcpListener }>) {
    this.#held = held;
  }

  get port(): i64 {
    return this.#held.listener.port;
  }

  // A connection, whose handshake runs in its first read or write.
  async accept(
    signal?: AbortSignal,
  ): Promise<TcpStream> throws IoError | AbortError {
    const given = signal;
    if (given !== null) return await this.#held.listener.accept(given);
    return await this.#held.listener.accept();
  }

  // Checks the PEM certificate chain and its private key, then has every connection accepted from
  // now on use them. Open connections keep the certificate they began with.
  reload(cert: string, key: string): void throws IoError {
    const why = this.#held.listener.reloadTls(cert, key);
    if (why.length > 0)
      throw new IoError("can't reload the TLS certificate: " + why);
  }

  clone(): TlsListener {
    return new TlsListener(this.#held.clone());
  }
}

// What a TLS stream's session agreed, in fsh_rt_tls_session's fields.
function __tlsSession(conn: Ref<TcpStream>): string[] throws IoError {
  const said = conn.tlsSession();
  const fields = said.split("\x01");
  if (fields.length < 4)
    throw new IoError("tls.sessionInfo can't read the session: " + said);
  return fields;
}

async function __tlsListen(
  host: string,
  port: i64,
  cert: string,
  key: string,
): Promise<TlsListener> throws IoError {
  let listener: TcpListener;
  try {
    listener = await TcpListener.bind(host, port);
  } catch (e) {
    throw __listenBindError(host, port, e);
  }
  const why = listener.listenTls(cert, key);
  if (why.length > 0)
    throw new IoError("tls.listen can't use its certificate: " + why);
  return new TlsListener(shared({ listener }));
}
