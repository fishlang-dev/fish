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

type TlsClientAuth = "none" | "optional" | "require";

type ClientCertificate = {
  subject: string;
  issuer: string;
  subjectAltNames: string[];
  subjectAltName?: string;
  serialNumber: string;
  notBefore: string;
  notAfter: string;
  validFrom: string;
  validTo: string;
  fingerprint256: string;
  valid: boolean;
};

type TlsReloadOptions = {
  cert?: string;
  key?: string;
  ca?: string | u8[];
  clientAuth?: TlsClientAuth;
  requestCert?: boolean;
  rejectUnauthorized?: boolean;
};

type __TlsListenerState = {
  cert: string;
  key: string;
  ca: string;
  mode: string;
};

function __tlsCaPem(ca: string | u8[] | null | undefined): string {
  if (ca === null || ca === undefined) return "";
  if (typeof ca === "string") return ca;
  return new TextDecoder().decode(ca);
}

function __tlsClientAuthMode(
  clientAuth: TlsClientAuth | null | undefined,
  requestCert: boolean | null | undefined,
  rejectUnauthorized: boolean | null | undefined,
  caPem: Ref<string>,
): string throws IoError {
  let mode = "0";
  if (clientAuth !== null && clientAuth !== undefined) {
    if (clientAuth === "optional") mode = "1";
    else if (clientAuth === "require") mode = "2";
    else mode = "0";
  } else if (requestCert === true) {
    mode = rejectUnauthorized === false ? "1" : "2";
  } else if (rejectUnauthorized === true && caPem.length > 0) {
    mode = "2";
  }
  if (mode !== "0" && caPem.length === 0) {
    throw new IoError(
      "client certificate verification requires a non-empty 'ca' PEM bundle",
    );
  }
  return mode;
}

function __tlsPackServerKey(key: string, mode: string, caPem: string): string {
  if (mode === "0" && caPem.length === 0) return key;
  return key + "\x01" + mode + "\x01" + caPem;
}

function __tlsListenerOf(
  listener: TcpListener,
  cert: string,
  key: string,
  ca: string,
  mode: string,
): TlsListener {
  return new TlsListener(
    shared({
      listener: listener,
      state: new Lock<__TlsListenerState>({
        cert: cert,
        key: key,
        ca: ca,
        mode: mode,
      }),
    }),
  );
}

// A TCP listener whose connections speak TLS as the server, from tls.listen, or serve's own. Its
// clones share it, so one can reload the certificate and client CA while another accepts.
class TlsListener {
  #held: shared<{ listener: TcpListener; state: Lock<__TlsListenerState> }>;

  constructor(
    held: shared<{ listener: TcpListener; state: Lock<__TlsListenerState> }>,
  ) {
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

  // Checks the PEM certificate chain, private key, and optional client-verification CA/mode,
  // then swaps the listener's SSL context atomically for all subsequent handshakes.
  // Open connections keep the certificate and CA they began with.
  reload(
    certOrOptions: string | TlsReloadOptions,
    key?: string,
    options?: TlsReloadOptions,
  ): void throws IoError {
    const prev = this.#held.state.update((s) => s.clone());
    let nextCert = prev.cert;
    let nextKey = prev.key;
    let nextCa = prev.ca;
    let nextMode = prev.mode;
    let opts: TlsReloadOptions | null = null;
    if (typeof certOrOptions === "string") {
      nextCert = certOrOptions;
      nextKey = key ?? "";
      opts = options;
    } else {
      opts = certOrOptions;
      if (opts.cert !== null && opts.cert !== undefined) nextCert = opts.cert;
      if (opts.key !== null && opts.key !== undefined) nextKey = opts.key;
    }
    if (opts !== null && opts !== undefined) {
      if (opts.ca !== null && opts.ca !== undefined) {
        nextCa = __tlsCaPem(opts.ca);
      }
      if (
        (opts.clientAuth !== null && opts.clientAuth !== undefined) ||
        (opts.requestCert !== null && opts.requestCert !== undefined) ||
        (opts.rejectUnauthorized !== null &&
          opts.rejectUnauthorized !== undefined)
      ) {
        nextMode = __tlsClientAuthMode(
          opts.clientAuth,
          opts.requestCert,
          opts.rejectUnauthorized,
          nextCa,
        );
      } else if (nextMode !== "0" && nextCa.length === 0) {
        throw new IoError(
          "client certificate verification requires a non-empty 'ca' PEM bundle",
        );
      }
    }
    const packed = __tlsPackServerKey(
      nextKey.clone(),
      nextMode.clone(),
      nextCa.clone(),
    );
    const why = this.#held.listener.reloadTls(nextCert.clone(), packed);
    if (why.length > 0)
      throw new IoError("can't reload the TLS certificate: " + why);
    this.#held.state.update((s) => {
      s.cert = nextCert;
      s.key = nextKey;
      s.ca = nextCa;
      s.mode = nextMode;
    });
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

// The verified peer certificate on a TLS stream after handshake, or null if none was presented.
function __tlsClientCert(conn: Ref<TcpStream>): ClientCertificate | null {
  const said = conn.tlsSession();
  const fields = said.split("\x01");
  if (fields.length < 8) return null;
  const validFrom = fields[5].clone();
  const validTo = fields[6].clone();
  const sanStr = fields.length >= 9 ? fields[8].clone() : "";
  const serialNumber = fields.length >= 10 ? fields[9].clone() : "";
  const valid = fields.length >= 11 ? fields[10] === "1" : true;
  let names: string[] = [];
  if (fields.length >= 12 && fields[11].length > 0) {
    for (const entry of fields[11].split("\x02")) {
      if (entry.length > 0) names.push(entry);
    }
  }
  return {
    subject: fields[3].clone(),
    issuer: fields[4].clone(),
    subjectAltNames: names,
    subjectAltName: sanStr.length > 0 ? sanStr : undefined,
    serialNumber: serialNumber,
    notBefore: validFrom.clone(),
    notAfter: validTo.clone(),
    validFrom: validFrom,
    validTo: validTo,
    fingerprint256: fields[7].clone(),
    valid: valid,
  };
}

async function __tlsListen(
  host: string,
  port: i64,
  cert: string,
  key: string,
  ca?: string,
  mode?: string,
): Promise<TlsListener> throws IoError {
  const caPem = ca ?? "";
  const authMode = mode ?? "0";
  let listener: TcpListener;
  try {
    listener = await TcpListener.bind(host, port);
  } catch (e) {
    throw __listenBindError(host, port, e);
  }
  const packed = __tlsPackServerKey(
    key.clone(),
    authMode.clone(),
    caPem.clone(),
  );
  const why = listener.listenTls(cert.clone(), packed);
  if (why.length > 0)
    throw new IoError("tls.listen can't use its certificate: " + why);
  return __tlsListenerOf(listener, cert, key, caPem, authMode);
}
