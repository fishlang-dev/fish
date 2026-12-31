// Node's node:dgram UDP sockets over Fish's built-in UdpSocket: createSocket("udp4" | "udp6"),
// bind, send, connect/disconnect, address/remoteAddress, socket options, and async reads through
// receive(), for await, or on("message", ...).
import { isIP } from "std:net";

export type SocketType = "udp4" | "udp6";

export type SocketOptions = {
  type: SocketType;
  reuseAddr?: boolean;
  ipv6Only?: boolean;
  recvBufferSize?: i64;
  sendBufferSize?: i64;
  signal?: AbortSignal;
};

export type BindOptions = {
  port?: i64;
  address?: string;
  exclusive?: boolean;
};

export type AddressInfo = {
  address: string;
  family: string;
  port: i64;
};

export type RemoteInfo = {
  address: string;
  family: string;
  port: i64;
  size: i64;
};

export type Datagram = {
  msg: u8[];
  rinfo: RemoteInfo;
};

export type MessageListener = (msg: u8[], rinfo: RemoteInfo) => void;
export type VoidListener = () => void;
export type SendCallback = (err: Error | null, bytes: i64) => void;

function __dgramError(
  message: string,
  code: string,
  syscall: string,
): IoError {
  let err = new IoError(message);
  err.code = code;
  err.syscall = syscall;
  return err;
}

function __dgramFamily(host: Ref<string>, type: SocketType): string {
  if (host.includes(":")) return "IPv6";
  if (host.includes(".")) return "IPv4";
  return type === "udp6" ? "IPv6" : "IPv4";
}

function __dgramDefaultBindHost(type: SocketType): string {
  return type === "udp6" ? "::" : "0.0.0.0";
}

function __dgramDefaultTargetHost(type: SocketType): string {
  return type === "udp6" ? "::1" : "127.0.0.1";
}

function __dgramNormalizeHost(
  host: string | undefined,
  type: SocketType,
  forBind: boolean,
): string {
  if (host === undefined || host === "")
    return forBind
      ? __dgramDefaultBindHost(type)
      : __dgramDefaultTargetHost(type);
  if (host === "localhost") return __dgramDefaultTargetHost(type);
  return host;
}

function __dgramCanonicalHost(host: Ref<string>): string {
  if (host.startsWith("::ffff:")) return host.slice(7);
  return host.clone();
}

function __dgramSamePeer(
  host: Ref<string>,
  port: i64,
  remoteHost: Ref<string>,
  remotePort: i64,
): boolean {
  if (port !== remotePort) return false;
  if (host === remoteHost) return true;
  return __dgramCanonicalHost(host) === __dgramCanonicalHost(remoteHost);
}

class SocketInner {
  udp: UdpSocket | null = null;
  bound: boolean = false;
  pumping: boolean = false;
  localHost: string = "";
  localPort: i64 = 0;
  remoteHost: string | null = null;
  remotePort: i64 = 0;
  broadcast: boolean = false;
  ttl: i64 = 64;
  listeners: MessageListener[] = [];
  onceListeners: MessageListener[] = [];
}

class SocketState {
  type: SocketType;
  closed: Atomic<i64> = new Atomic(0);
  stopper: AbortController = new AbortController();
  externalSignal: AbortSignal | null;
  inner: Lock<SocketInner> = new Lock(new SocketInner());

  constructor(type: SocketType, signal: AbortSignal | null) {
    this.type = type;
    this.externalSignal = signal;
  }
}

function __dgramIsClosed(state: Ref<shared<SocketState>>): boolean {
  if (state.closed.load() !== 0) return true;
  const ext = state.externalSignal.clone();
  if (ext !== null && ext.aborted) {
    if (state.closed.exchange(1) === 0) {
      state.stopper.abort();
      state.inner.update((s: Mut<SocketInner>) => {
        s.udp = null;
        s.bound = false;
        s.pumping = false;
        s.remoteHost = null;
        s.remotePort = 0;
        s.listeners = [];
        s.onceListeners = [];
      });
    }
    return true;
  }
  return false;
}

function __dgramStopSignal(state: Ref<shared<SocketState>>): AbortSignal {
  const ext = state.externalSignal.clone();
  if (ext === null) return state.stopper.signal;
  return AbortSignal.any([state.stopper.signal, ext]);
}

async function __dgramPump(state: shared<SocketState>): Promise<void> {
  while (!__dgramIsClosed(state)) {
    const udp = state.inner.update((s: Mut<SocketInner>): UdpSocket | null => {
      if (
        s.udp === null ||
        (s.listeners.length === 0 && s.onceListeners.length === 0)
      ) {
        s.pumping = false;
        return null;
      }
      return s.udp.clone();
    });
    if (udp === null) {
      __dgramIsClosed(state);
      return;
    }
    try {
      const got = await udp.receiveFrom(__dgramStopSignal(state));
      let matched = true;
      let dispatch: MessageListener[] = [];
      state.inner.update((s: Mut<SocketInner>) => {
        if (
          s.remoteHost !== null &&
          !__dgramSamePeer(got.host, got.port, s.remoteHost!, s.remotePort)
        ) {
          matched = false;
          return;
        }
        for (const fn of s.listeners) dispatch.push(fn.clone());
        while (s.onceListeners.length > 0) {
          const fn = s.onceListeners.shift()!;
          dispatch.push(fn);
        }
      });
      if (matched) {
        const size = got.bytes.length as i64;
        const rinfo: RemoteInfo = {
          address: got.host.clone(),
          family: __dgramFamily(got.host, state.type),
          port: got.port,
          size: size,
        };
        for (const fn of dispatch) fn(got.bytes.clone(), rinfo.clone());
      }
      const keepGoing = state.inner.update((s: Mut<SocketInner>): boolean => {
        if (
          s.udp === null ||
          (s.listeners.length === 0 && s.onceListeners.length === 0)
        ) {
          s.pumping = false;
          return false;
        }
        return true;
      });
      if (!keepGoing) {
        __dgramIsClosed(state);
        return;
      }
    } catch (_e) {
      break;
    }
  }
  state.inner.update((s: Mut<SocketInner>) => {
    s.pumping = false;
  });
  __dgramIsClosed(state);
}

async function __dgramMaybeStartPump(state: shared<SocketState>): Promise<void> {
  if (__dgramIsClosed(state)) return;
  const shouldStart = state.inner.update((s: Mut<SocketInner>): boolean => {
    if (
      s.pumping ||
      !s.bound ||
      s.udp === null ||
      (s.listeners.length === 0 && s.onceListeners.length === 0)
    )
      return false;
    s.pumping = true;
    return true;
  });
  if (shouldStart) spawn(__dgramPump(state));
}

// A UDP socket wrapping Fish's UdpSocket with Node's node:dgram API.
export class Socket {
  #state: shared<SocketState>;

  constructor(type: SocketType, signal: AbortSignal | null = null) {
    const alreadyAborted = signal !== null && signal.aborted;
    this.#state = shared(new SocketState(type, signal));
    if (alreadyAborted) {
      this.#state.closed.store(1);
      this.#state.stopper.abort();
    }
  }

  clone(): Socket {
    let copy = new Socket(this.#state.type);
    copy.#state = this.#state.clone();
    return copy;
  }

  // Binds the socket to a local port and address. Accepts bind(), bind(port),
  // bind(port, address), bind(port, address, cb), bind(port, cb), bind(cb),
  // or bind(options, cb).
  async bind(
    port?: i64 | BindOptions | VoidListener,
    address?: string | VoidListener,
    callback?: VoidListener,
  ): Promise<void> throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "bind");

    let targetPort: i64 = 0;
    let targetHost: string | undefined = undefined;
    let cb: VoidListener | undefined = callback;

    if (typeof port === "function") {
      cb = port;
    } else if (typeof port === "number") {
      targetPort = port;
      if (typeof address === "function") cb = address;
      else if (typeof address === "string") targetHost = address;
    } else if (port !== undefined) {
      targetPort = port.port ?? 0;
      targetHost = port.address;
      if (typeof address === "function") cb = address;
    }

    if (targetPort < 0 || targetPort > 65535)
      throw __dgramError(
        "Port " + String(targetPort) + " is outside 0 to 65535",
        "EINVAL",
        "bind",
      );

    const already = this.#state.inner.update(
      (s: Mut<SocketInner>): boolean => s.bound,
    );
    if (already)
      throw __dgramError("Socket is already bound", "EINVAL", "bind");

    const host = __dgramNormalizeHost(targetHost, this.#state.type, true);
    let udp: UdpSocket;
    try {
      udp = await UdpSocket.bind(host, targetPort);
    } catch (e) {
      throw __listenBindError(host, targetPort, e);
    }
    const local = udp.localAddr();

    let conflict = false;
    let closedDuringBind = false;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      if (__dgramIsClosed(this.#state)) {
        closedDuringBind = true;
        return;
      }
      if (s.bound) {
        conflict = true;
        return;
      }
      s.udp = udp;
      s.bound = true;
      s.localHost = local.host.clone();
      s.localPort = local.port;
    });

    if (closedDuringBind)
      throw __dgramError("Socket is closed", "EBADF", "bind");
    if (conflict)
      throw __dgramError("Socket is already bound", "EINVAL", "bind");

    await __dgramMaybeStartPump(this.#state.clone());
    if (cb !== undefined) cb();
  }

  // Ensures the socket is bound before an operation that auto-binds in Node (send, connect).
  private async ensureBound(): Promise<void> throws IoError {
    const isBound = this.#state.inner.update(
      (s: Mut<SocketInner>): boolean => s.bound,
    );
    if (!isBound) await this.bind();
  }

  // Sends a datagram. Supports:
  // - send(msg, port, address?, callback?)
  // - send(msg, offset, length, port, address?, callback?)
  // - send(msg, callback?) and send(msg, offset, length, callback?) when connected.
  async send(
    msg: string | u8[],
    offsetOrPort?: i64 | SendCallback,
    lengthOrAddress?: i64 | string | SendCallback,
    portOrCallback?: i64 | SendCallback,
    addressOrCallback?: string | SendCallback,
    callback?: SendCallback,
  ): Promise<i64> throws IoError | RangeError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Not running", "EBADF", "send");

    const data: u8[] =
      typeof msg === "string" ? new TextEncoder().encode(msg) : msg;

    let hasSlice = false;
    let offset: i64 = 0;
    let length: i64 = data.length as i64;
    let hasPort = false;
    let port: i64 = 0;
    let addr: string | undefined = undefined;
    let cb: SendCallback | undefined = callback;

    if (offsetOrPort === undefined) {
      // send(msg)
    } else if (typeof offsetOrPort === "function") {
      // send(msg, cb)
      cb = offsetOrPort;
    } else {
      // offsetOrPort is i64
      if (lengthOrAddress === undefined) {
        // send(msg, port)
        hasPort = true;
        port = offsetOrPort;
      } else if (typeof lengthOrAddress === "string") {
        // send(msg, port, address, [cb])
        hasPort = true;
        port = offsetOrPort;
        addr = lengthOrAddress;
        if (typeof portOrCallback === "function") cb = portOrCallback;
      } else if (typeof lengthOrAddress === "function") {
        // send(msg, port, cb)
        hasPort = true;
        port = offsetOrPort;
        cb = lengthOrAddress;
      } else {
        // lengthOrAddress is i64 -> send(msg, offset, length, ...)
        hasSlice = true;
        offset = offsetOrPort;
        length = lengthOrAddress;
        if (portOrCallback === undefined) {
          // send(msg, offset, length)
        } else if (typeof portOrCallback === "function") {
          // send(msg, offset, length, cb)
          cb = portOrCallback;
        } else {
          // portOrCallback is i64 -> send(msg, offset, length, port, ...)
          hasPort = true;
          port = portOrCallback;
          if (typeof addressOrCallback === "function") cb = addressOrCallback;
          else if (typeof addressOrCallback === "string")
            addr = addressOrCallback;
        }
      }
    }

    const total = data.length as i64;
    if (hasSlice) {
      if (offset < 0 || offset > total)
        throw new RangeError("Offset is out of bounds: " + String(offset));
      if (length < 0 || length > total - offset)
        throw new RangeError("Length is out of bounds: " + String(length));
    }
    const payload: u8[] = hasSlice ? data.slice(offset, offset + length) : data;

    await this.ensureBound();

    let udp: UdpSocket | null = null;
    let remoteHost: string | null = null;
    let remotePort: i64 = 0;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      if (s.udp !== null) udp = s.udp.clone();
      remoteHost = s.remoteHost !== null ? s.remoteHost.clone() : null;
      remotePort = s.remotePort;
    });

    if (__dgramIsClosed(this.#state) || udp === null)
      throw __dgramError("Not running", "EBADF", "send");

    let targetHost = "";
    let targetPort: i64 = 0;
    if (remoteHost !== null) {
      if (hasPort || addr !== undefined)
        throw __dgramError("Socket is already connected", "EISCONN", "send");
      targetHost = remoteHost!;
      targetPort = remotePort;
    } else {
      if (!hasPort)
        throw __dgramError("Socket is not connected", "ENOTCONN", "send");
      if (port < 1 || port > 65535)
        throw __dgramError(
          "Port " + String(port) + " is outside 1 to 65535",
          "EINVAL",
          "send",
        );
      targetHost = __dgramNormalizeHost(addr, this.#state.type, false);
      targetPort = port;
    }

    const sent = payload.length as i64;
    try {
      await udp!.sendTo(
        payload,
        targetHost,
        targetPort,
        __dgramStopSignal(this.#state),
      );
    } catch (e) {
      if (e instanceof AbortError)
        throw __dgramError("Socket is closed", "EBADF", "send");
      throw e;
    }
    if (cb !== undefined) cb(null, sent);
    await __dgramMaybeStartPump(this.#state.clone());
    return sent;
  }

  // Returns the local address the socket is bound to.
  address(): AddressInfo throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("getsockname EBADF", "EBADF", "getsockname");
    let bound = false;
    let host = "";
    let port: i64 = 0;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      bound = s.bound;
      host = s.localHost.clone();
      port = s.localPort;
    });
    if (!bound)
      throw __dgramError("getsockname EBADF", "EBADF", "getsockname");
    return {
      address: host.clone(),
      family: __dgramFamily(host, this.#state.type),
      port: port,
    };
  }

  // Associates the socket with a remote address and port; subsequent send() calls omit them.
  async connect(
    port: i64,
    address?: string | VoidListener,
    callback?: VoidListener,
  ): Promise<void> throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "connect");
    if (port < 1 || port > 65535)
      throw __dgramError(
        "Port " + String(port) + " is outside 1 to 65535",
        "EINVAL",
        "connect",
      );

    let addr: string | undefined = undefined;
    let cb: VoidListener | undefined = callback;
    if (typeof address === "function") cb = address;
    else if (typeof address === "string") addr = address;

    const host = __dgramNormalizeHost(addr, this.#state.type, false);
    const ver = isIP(host.clone());
    if (ver === 0 || (this.#state.type === "udp4" && ver !== 4))
      throw __dgramError(
        "'" + host + "' is not a valid IP address",
        "EINVAL",
        "connect",
      );

    const already = this.#state.inner.update(
      (s: Mut<SocketInner>): boolean => s.remoteHost !== null,
    );
    if (already)
      throw __dgramError("Socket is already connected", "EISCONN", "connect");

    await this.ensureBound();

    let conflict = false;
    let closedDuringConnect = false;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      if (__dgramIsClosed(this.#state)) {
        closedDuringConnect = true;
        return;
      }
      if (s.remoteHost !== null) {
        conflict = true;
        return;
      }
      s.remoteHost = host.clone();
      s.remotePort = port;
    });

    if (closedDuringConnect)
      throw __dgramError("Socket is closed", "EBADF", "connect");
    if (conflict)
      throw __dgramError("Socket is already connected", "EISCONN", "connect");

    await __dgramMaybeStartPump(this.#state.clone());
    if (cb !== undefined) cb();
  }

  // Disassociates a connected socket from its remote peer.
  disconnect(): void throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "disconnect");
    let wasConnected = false;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      if (s.remoteHost !== null) {
        wasConnected = true;
        s.remoteHost = null;
        s.remotePort = 0;
      }
    });
    if (!wasConnected)
      throw __dgramError("Socket is not connected", "ENOTCONN", "disconnect");
  }

  // Returns the remote endpoint address of a connected socket.
  remoteAddress(): AddressInfo throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "getpeername");
    let host: string | null = null;
    let port: i64 = 0;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      if (s.remoteHost !== null) {
        host = s.remoteHost.clone();
        port = s.remotePort;
      }
    });
    if (host === null)
      throw __dgramError("Socket is not connected", "ENOTCONN", "getpeername");
    return {
      address: host!.clone(),
      family: __dgramFamily(host!, this.#state.type),
      port: port,
    };
  }

  // Enables or disables SO_BROADCAST on the underlying socket.
  setBroadcast(flag: boolean): void throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "setsockopt");
    const udp = this.#state.inner.update((s: Mut<SocketInner>): UdpSocket | null =>
      s.udp !== null ? s.udp.clone() : null,
    );
    if (udp === null)
      throw __dgramError("Socket is not bound", "EBADF", "setsockopt");
    udp.setBroadcast(flag);
    this.#state.inner.update((s: Mut<SocketInner>) => {
      s.broadcast = flag;
    });
  }

  // Sets the IP_TTL option (1 to 255 hops).
  setTTL(ttl: i64): i64 throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "setsockopt");
    const bound = this.#state.inner.update(
      (s: Mut<SocketInner>): boolean => s.bound,
    );
    if (!bound)
      throw __dgramError("Socket is not bound", "EBADF", "setsockopt");
    if (ttl < 1 || ttl > 255)
      throw __dgramError(
        "TTL must be between 1 and 255",
        "EINVAL",
        "setsockopt",
      );
    this.#state.inner.update((s: Mut<SocketInner>) => {
      s.ttl = ttl;
    });
    return ttl;
  }

  // Sets the IP_MULTICAST_TTL / IPV6_MULTICAST_HOPS option (0 to 255).
  setMulticastTTL(ttl: i64): i64 throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "setsockopt");
    const udp = this.#state.inner.update((s: Mut<SocketInner>): UdpSocket | null =>
      s.udp !== null ? s.udp.clone() : null,
    );
    if (udp === null)
      throw __dgramError("Socket is not bound", "EBADF", "setsockopt");
    udp.setMulticastTtl(ttl);
    return ttl;
  }

  // Enables or disables multicast loopback.
  setMulticastLoopback(flag: boolean): boolean throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "setsockopt");
    const udp = this.#state.inner.update((s: Mut<SocketInner>): UdpSocket | null =>
      s.udp !== null ? s.udp.clone() : null,
    );
    if (udp === null)
      throw __dgramError("Socket is not bound", "EBADF", "setsockopt");
    udp.setMulticastLoop(flag);
    return flag;
  }

  // Joins a multicast group on an optional interface.
  addMembership(
    multicastAddress: string,
    multicastInterface?: string,
  ): void throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "setsockopt");
    const udp = this.#state.inner.update((s: Mut<SocketInner>): UdpSocket | null =>
      s.udp !== null ? s.udp.clone() : null,
    );
    if (udp === null)
      throw __dgramError("Socket is not bound", "EBADF", "setsockopt");
    if (multicastInterface === undefined) udp.joinMulticast(multicastAddress);
    else udp.joinMulticast(multicastAddress, multicastInterface);
  }

  // Leaves a multicast group on an optional interface.
  dropMembership(
    multicastAddress: string,
    multicastInterface?: string,
  ): void throws IoError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "setsockopt");
    const udp = this.#state.inner.update((s: Mut<SocketInner>): UdpSocket | null =>
      s.udp !== null ? s.udp.clone() : null,
    );
    if (udp === null)
      throw __dgramError("Socket is not bound", "EBADF", "setsockopt");
    if (multicastInterface === undefined) udp.leaveMulticast(multicastAddress);
    else udp.leaveMulticast(multicastAddress, multicastInterface);
  }

  // Closes the underlying socket and aborts any pending receives or message loops.
  close(callback?: VoidListener): void {
    if (this.#state.closed.exchange(1) !== 0) return;
    this.#state.stopper.abort();
    this.#state.inner.update((s: Mut<SocketInner>) => {
      s.udp = null;
      s.bound = false;
      s.pumping = false;
      s.remoteHost = null;
      s.remotePort = 0;
      s.listeners = [];
      s.onceListeners = [];
    });
    if (callback !== undefined) callback();
  }

  // Registers a listener for incoming datagrams ("message"). Attach before bind() so the
  // background receive loop starts lazily when listeners are present.
  on(event: string, listener: MessageListener): void {
    if (event !== "message" || __dgramIsClosed(this.#state)) return;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      s.listeners.push(listener);
    });
  }

  // Registers a one-shot listener for the next incoming datagram ("message").
  once(event: string, listener: MessageListener): void {
    if (event !== "message" || __dgramIsClosed(this.#state)) return;
    this.#state.inner.update((s: Mut<SocketInner>) => {
      s.onceListeners.push(listener);
    });
  }

  // Reads the next incoming datagram asynchronously.
  async receive(signal?: AbortSignal): Promise<Datagram> throws IoError | AbortError {
    if (__dgramIsClosed(this.#state))
      throw __dgramError("Socket is closed", "EBADF", "recvmsg");
    const udp = this.#state.inner.update((s: Mut<SocketInner>): UdpSocket | null =>
      s.udp !== null ? s.udp.clone() : null,
    );
    if (udp === null)
      throw __dgramError("Socket is not bound", "EBADF", "recvmsg");
    const baseStop = __dgramStopSignal(this.#state);
    const waitSignal =
      signal === undefined
        ? baseStop
        : AbortSignal.any([baseStop, signal.clone()]);
    while (true) {
      const got = await udp.receiveFrom(waitSignal.clone());
      let matched = true;
      this.#state.inner.update((s: Mut<SocketInner>) => {
        if (
          s.remoteHost !== null &&
          !__dgramSamePeer(got.host, got.port, s.remoteHost!, s.remotePort)
        )
          matched = false;
      });
      if (!matched) continue;
      const size = got.bytes.length as i64;
      return {
        msg: got.bytes,
        rinfo: {
          address: got.host.clone(),
          family: __dgramFamily(got.host, this.#state.type),
          port: got.port,
          size: size,
        },
      };
    }
  }

  // Iterates incoming datagrams until the socket is closed.
  async *[Symbol.asyncIterator](): AsyncGenerator<Datagram> {
    while (!__dgramIsClosed(this.#state)) {
      try {
        const d = await this.receive();
        yield d;
      } catch (_e) {
        return;
      }
    }
  }
}

// Creates a dgram.Socket for "udp4" or "udp6", optionally attaching a "message" listener.
export function createSocket(
  typeOrOptions: SocketType | SocketOptions,
  callback?: MessageListener,
): Socket {
  const type: SocketType =
    typeof typeOrOptions === "string" ? typeOrOptions : typeOrOptions.type;
  const signal: AbortSignal | null =
    typeof typeOrOptions === "string"
      ? null
      : (typeOrOptions.signal ?? null);
  const socket = new Socket(type, signal);
  if (callback !== undefined) socket.on("message", callback);
  return socket;
}
