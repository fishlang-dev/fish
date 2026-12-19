// serverName is the name the certificate must be for, when it isn't host; ca is PEM certificates
// trusted in place of the system's.
export type ConnectOptions = {
  serverName?: string;
  ca?: string;
  signal?: AbortSignal;
};

export async function connect(
  host: string,
  port: i64,
  options: ConnectOptions = {},
): Promise<TcpStream> throws IoError | AbortError {
  const given = options.signal;
  const signal = given ?? new AbortController().signal;
  const conn = await TcpStream.connect(host, port, signal.clone());
  await __tlsClient(conn, options.serverName ?? host, options.ca ?? "", signal);
  return conn;
}

// The peer's certificate: its subject and issuer as Node's X509Certificate gives them, an
// attribute a line, as "CN=localhost"; its validity as OpenSSL prints times, as
// "Nov  1 22:21:09 2026 GMT"; and the SHA-256 of its DER as colon-separated uppercase hex.
export type PeerCertificate = {
  subject: string;
  issuer: string;
  validFrom: string;
  validTo: string;
  fingerprint256: string;
};

// version is as "TLSv1.3" and cipher OpenSSL's name for the suite. alpnProtocol is null when ALPN
// chose none, and peerCertificate when the peer sent none, as a client a server doesn't ask
// for one doesn't.
export type SessionInfo = {
  version: string;
  cipher: string;
  alpnProtocol: string | null;
  peerCertificate: PeerCertificate | null;
};

// What a TLS stream's session agreed, once its handshake has run: tls.connect's has, and an
// accepted connection's runs in its first read or write.
export function sessionInfo(conn: Ref<TcpStream>): SessionInfo throws IoError {
  const fields = __tlsSession(conn);
  const alpn = fields[2].clone();
  let peer: PeerCertificate | null = null;
  if (fields.length >= 8)
    peer = {
      subject: fields[3].clone(),
      issuer: fields[4].clone(),
      validFrom: fields[5].clone(),
      validTo: fields[6].clone(),
      fingerprint256: fields[7].clone(),
    };
  return {
    version: fields[0].clone(),
    cipher: fields[1].clone(),
    alpnProtocol: alpn.length > 0 ? alpn : null,
    peerCertificate: peer,
  };
}

// cert is a PEM certificate chain and key its private key.
export type ListenOptions = { cert: string; key: string };

// A TLS server's listener on host and port; port 0 takes any free port.
export async function listen(
  host: string,
  port: i64,
  options: ListenOptions,
): Promise<TlsListener> throws IoError {
  return await __tlsListen(host, port, options.cert, options.key);
}
