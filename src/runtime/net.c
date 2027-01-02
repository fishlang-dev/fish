// Whether a descriptor is a stream socket that listens.
static int fsh_listens(int fd) {
  int listening = 0;
  socklen_t n = sizeof listening;
  // macOS answers SO_ACCEPTCONN with ENOPROTOOPT; there, a stream socket with no peer listens.
  if (getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &listening, &n) < 0) {
    int type = 0;
    socklen_t typed = sizeof type;
    struct sockaddr_storage peer = {0};
    socklen_t peer_size = sizeof peer;
    listening = getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &typed) == 0 && type == SOCK_STREAM && getpeername(fd, (struct sockaddr *)&peer, &peer_size) < 0 && errno == ENOTCONN;
  }
  return listening;
}

// The port a descriptor listens on for TCP, or -1 when it isn't a listening TCP socket.
static int64_t fsh_listening_port(int fd) {
  struct sockaddr_storage at = {0};
  socklen_t size = sizeof at;
  if (!fsh_listens(fd)) return -1;
  if (getsockname(fd, (struct sockaddr *)&at, &size) < 0 || (at.ss_family != AF_INET && at.ss_family != AF_INET6)) return -1;
  return ntohs(at.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&at)->sin6_port : ((struct sockaddr_in *)&at)->sin_port);
}

// Whether a listener was handed over and taken, the only case in which this process says it is
// ready: one that bound a socket of its own isn't serving where the old one was.
static int32_t fsh_adopted = 0;

// The listener the process that started this one handed over, for a bind on its port, taken once.
static int fsh_inherited_listener(int64_t port) {
  const char *named = getenv("FISH_LISTEN_FDS");
  if (named == NULL) return -1;
  char *end = NULL;
  long fd = strtol(named, &end, 10);
  unsetenv("FISH_LISTEN_FDS");
  if (end == named || *end != 0 || fd < 3 || fd > INT_MAX) return -1;
  int64_t bound = fsh_listening_port((int)fd);
  if (bound < 0) return -1;
  if (port != 0 && bound != port) {
    close((int)fd);
    return -1;
  }
  fsh_adopted = 1;
  return (int)fd;
}

// Tells the process that started this one for a restart that it listens, once; closing the pipe
// unwritten tells it the handover failed.
void fsh_rt_restart_ready(void) {
  const char *named = getenv("FISH_READY_FD");
  if (named == NULL) return;
  long fd = strtol(named, NULL, 10);
  unsetenv("FISH_READY_FD");
  if (fd < 3 || fd > INT_MAX) return;
  if (fsh_adopted) {
    char one = 1;
    ssize_t wrote = write((int)fd, &one, 1);
    (void)wrote;
  }
  close((int)fd);
}

// systemd's socket activation, as sd_listen_fds reads it: LISTEN_FDS descriptors from 3, when
// LISTEN_PID is this process. The variables are unset once read so a child doesn't take the
// descriptors as its own, which are made close-on-exec for the same reason.
static int fsh_activated_count = 0;

static void fsh_activation_read(void) {
  fsh_env_hold();
  const char *pid = getenv("LISTEN_PID"), *fds = getenv("LISTEN_FDS");
  if (pid != NULL && fds != NULL) {
    char *end = NULL;
    long owner = strtol(pid, &end, 10);
    int mine = end != pid && *end == 0 && owner == (long)getpid();
    long count = strtol(fds, &end, 10);
    if (mine && end != fds && *end == 0 && count > 0 && count <= 65536) {
      for (int fd = 3; fd < 3 + count; fd++) fcntl(fd, F_SETFD, FD_CLOEXEC);
      if (count > fsh_activated_count) fsh_activated_count = (int)count;
    }
  }
  if (pid != NULL || fds != NULL) {
    unsetenv("LISTEN_PID");
    unsetenv("LISTEN_FDS");
    unsetenv("LISTEN_FDNAMES");
  }
  fsh_env_release();
}

// Whether a descriptor listens on the unix socket path.
static int fsh_listening_path(int fd, const char *path) {
  struct sockaddr_un at;
  socklen_t size = sizeof at;
  memset(&at, 0, sizeof at);
  if (!fsh_listens(fd) || getsockname(fd, (struct sockaddr *)&at, &size) < 0 || at.sun_family != AF_UNIX) return 0;
  return strncmp(at.sun_path, path, sizeof at.sun_path) == 0;
}

// A copy of the activated listener on port, any for port 0, or on the unix socket path when one is
// given; -1 when systemd passed none. A copy, so each bind owns what it closes and binding the
// same address twice shares the one socket.
static int fsh_activated_listener(int64_t port, const char *path) {
  fsh_activation_read();
  for (int fd = 3; fd < 3 + fsh_activated_count; fd++) {
    int64_t bound = path ? -1 : fsh_listening_port(fd);
    if (path ? fsh_listening_path(fd, path) : bound >= 0 && (port == 0 || bound == port)) return fcntl(fd, F_DUPFD_CLOEXEC, 3);
  }
  return -1;
}

// sd_notify: state, newline-separated assignments such as READY=1, sent as one datagram to the
// socket NOTIFY_SOCKET names, a path or, after '@', an abstract name. 0 once sent, -1 with no
// NOTIFY_SOCKET, or the errno of the failure.
int64_t fsh_rt_sd_notify(const char *state) {
  struct sockaddr_un at;
  memset(&at, 0, sizeof at);
  at.sun_family = AF_UNIX;
  size_t n = 0;
  fsh_env_hold();
  const char *named = getenv("NOTIFY_SOCKET");
  if (named != NULL) {
    n = strlen(named);
    if (n > 0 && n < sizeof at.sun_path) memcpy(at.sun_path, named, n);
  }
  fsh_env_release();
  if (named == NULL) return -1;
  if (n == 0 || n >= sizeof at.sun_path) return EINVAL;
  int abstract = at.sun_path[0] == '@';
  if (abstract) at.sun_path[0] = 0;
  socklen_t size = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + n + (abstract ? 0 : 1));
  int64_t failed = 0;
  int fd = socket(AF_UNIX, SOCK_DGRAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0 || sendto(fd, state, strlen(state), 0, (struct sockaddr *)&at, size) < 0) failed = errno;
  if (fd >= 0) close(fd);
  return failed;
}

static pid_t fsh_restart_pid = 0;

// Starts this program again, with its arguments and environment, handing it the listener on
// port: the reading end of the pipe it says it listens on, or -1 with errno.
int64_t fsh_rt_restart_spawn(int64_t port) {
  int listener = -1;
  // ponytail: scans descriptors for the listener; a handle passed from serve would skip it.
  for (int i = 3; i < 65536 && listener < 0; i++) if (fcntl(i, F_GETFD) >= 0 && fsh_listening_port(i) == port) listener = i;
  if (listener < 0) {
    errno = EBADF;
    return -1;
  }
  // A copy without close-on-exec is handed over: macOS's spawn closes a close-on-exec descriptor
  // even when it is dup2'd onto itself.
  listener = dup(listener);
  if (listener < 0) return -1;
  int ready[2];
  if (pipe(ready) < 0) {
    close(listener);
    return -1;
  }
  fcntl(ready[0], F_SETFD, FD_CLOEXEC);
  extern char **environ;
  fsh_env_hold();
  int64_t count = 0;
  while (environ[count] != NULL) count++;
  char **envp = fsh_rt_alloc((count + 3) * sizeof(char *));
  int64_t at = 0;
  for (int64_t i = 0; i < count; i++) if (strncmp(environ[i], "FISH_LISTEN_FDS=", 16) != 0 && strncmp(environ[i], "FISH_READY_FD=", 14) != 0) envp[at++] = environ[i];
  char listen_var[48], ready_var[48];
  snprintf(listen_var, sizeof listen_var, "FISH_LISTEN_FDS=%d", listener);
  snprintf(ready_var, sizeof ready_var, "FISH_READY_FD=%d", ready[1]);
  envp[at++] = listen_var;
  envp[at++] = ready_var;
  envp[at] = NULL;
  char **argv = fsh_rt_alloc((fsh_argc + 2) * sizeof(char *));
  argv[0] = fsh_exe;
  for (int32_t i = 1; i < fsh_argc; i++) argv[i] = fsh_argv[i];
  argv[fsh_argc > 0 ? fsh_argc : 1] = NULL;
  posix_spawn_file_actions_t actions;
  posix_spawn_file_actions_init(&actions);
  // A descriptor dup2'd onto itself is kept by POSIX_SPAWN_CLOEXEC_DEFAULT.
  for (int fd = 0; fd < 3; fd++) posix_spawn_file_actions_adddup2(&actions, fd, fd);
  posix_spawn_file_actions_adddup2(&actions, listener, listener);
  posix_spawn_file_actions_adddup2(&actions, ready[1], ready[1]);
  posix_spawnattr_t attributes;
  posix_spawnattr_init(&attributes);
#ifdef __APPLE__
  posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
#endif
  fflush(stdout);
  pid_t pid = 0;
  int failure = posix_spawn(&pid, fsh_exe, &actions, &attributes, argv, envp);
  fsh_env_release();
  posix_spawnattr_destroy(&attributes);
  posix_spawn_file_actions_destroy(&actions);
  fsh_rt_free(envp);
  fsh_rt_free(argv);
  close(ready[1]);
  close(listener);
  if (failure) {
    close(ready[0]);
    errno = failure;
    return -1;
  }
  fsh_restart_pid = pid;
  return ready[0];
}

// Waits up to ms for the new process to say it listens: 1 when it did, 0 when it ended first, -1
// when it took too long, and is stopped.
int64_t fsh_rt_restart_wait(int64_t fd, int64_t ms) {
  struct pollfd p = { (int)fd, POLLIN, 0 };
  int r;
  do r = poll(&p, 1, (int)ms); while (r < 0 && errno == EINTR);
  int64_t said = -1;
  char one = 0;
  if (r > 0) said = read((int)fd, &one, 1) == 1 ? 1 : 0;
  close((int)fd);
  if (said == -1 && fsh_restart_pid > 0) kill(fsh_restart_pid, SIGKILL);
  // A new process that ended or was stopped is reaped; one that listens lives on past this one.
  if (said != 1 && fsh_restart_pid > 0) waitpid(fsh_restart_pid, NULL, 0);
  fsh_restart_pid = 0;
  return said;
}

// serve's reusePort: this thread's next TCP bind sets SO_REUSEPORT. TcpListener.bind binds in its
// first poll, on the thread that asked, so the mark is taken by that bind and no other. Gives 0
// where the system has no SO_REUSEPORT.
static _Thread_local int fsh_reuse_port_next = 0;
int32_t fsh_rt_tcp_reuse_port(void) {
#ifdef SO_REUSEPORT
  fsh_reuse_port_next = 1;
  return 1;
#else
  return 0;
#endif
}

// 'TcpListener.bind(host, port)': listening at once, or 5 with the reason.
int32_t fsh_rt_tcp_bind(fsh_str *host, int64_t port, fsh_socket **out, fsh_str **message) {
  int reuse_port = fsh_reuse_port_next;
  fsh_reuse_port_next = 0;
  fsh_sim_init();
  if (fsh_sim_active) {
    char norm[64];
    if (!fsh_sim_normalize_host(host, port, norm, 0, message)) return 5;
    uint16_t bound = (uint16_t)port;
    if (bound == 0) {
      bound = fsh_sim_alloc_port(norm);
      if (bound == 0) {
        errno = EADDRNOTAVAIL;
        return fsh_io_failed(message, "can't listen there", "listen");
      }
    } else if (fsh_sim_port_in_use(norm, bound)) {
      errno = EADDRINUSE;
      return fsh_io_failed(message, "can't listen there", "listen");
    }
    *out = fsh_sim_socket_new(0, norm, bound);
    fsh_sim_listener_add((*out)->sim);
    return 1;
  }
  // A restart hands over the listener before its old process stops accepting.
  int inherited = fsh_inherited_listener(port);
  if (inherited < 0) inherited = fsh_activated_listener(port, NULL);
  if (inherited >= 0) {
    *out = fsh_socket_new(inherited);
    return 1;
  }
  struct sockaddr_storage at = {0};
  if (!fsh_address(host, port, &at, message)) return 5;
  int fd = socket(at.ss_family, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) return fsh_io_failed(message, "can't make a socket", "socket");
  int on = 1, off = 0;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
#ifdef SO_REUSEPORT
  if (reuse_port && setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, sizeof on) < 0) {
    int32_t failed = fsh_io_failed(message, "can't share the port", "setsockopt");
    close(fd);
    return failed;
  }
#else
  (void)reuse_port;
#endif
  // "::" takes IPv4 clients too, unless asked for IPv6 only.
  if (at.ss_family == AF_INET6) setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof off);
  if (bind(fd, (struct sockaddr *)&at, FSH_ADDRESS_SIZE(&at)) < 0 || listen(fd, 4096) < 0) {
    int32_t failed = fsh_io_failed(message, "can't listen there", "listen");
    close(fd);
    return failed;
  }
  *out = fsh_socket_new(fd);
  return 1;
}

// A simulated stream's half-close: shutting the write half sends the peer its end of stream, as a
// close does, and shutting the read half makes reads see the end.
static void fsh_sim_shutdown(fsh_sim_sock *s, int mode) {
  if (s->kind != 1 || s->closed) return;
  if (mode != SHUT_WR) {
    s->peer_eof = 1;
    fsh_sim_wake_all(&s->waiters);
  }
  if (mode == SHUT_RD || s->wr_shut) return;
  s->wr_shut = 1;
  if (s->peer && !s->peer->closed && !fsh_sim_stopping) {
    int64_t at = fsh_sim_next_deliver_at(s);
    fsh_sim_sock_retain(s->peer);
    fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_EOF, 0, s->peer, NULL, NULL, 0, "", 0 });
  }
}

// 'stream.shutdown(how)': the read half, the write half or both closed while the stream stays
// open, a TLS stream sending close_notify first; 0 for a how that is none of "read", "write" and
// "both". A peer already gone is no failure, as the half ends closed either way.
int32_t fsh_rt_socket_shutdown(fsh_socket *s, fsh_str *how) {
  char *c = fsh_rt_str_cstring(how);
  int mode = !c ? -1 : strcmp(c, "read") == 0 ? SHUT_RD : strcmp(c, "write") == 0 ? SHUT_WR : strcmp(c, "both") == 0 ? SHUT_RDWR : -1;
  fsh_rt_free(c);
  if (mode < 0) return 0;
  if (s->sim) {
    if (mode != SHUT_RD && s->tls && s->tls_ops) s->tls_ops->shutdown(s);
    fsh_sim_shutdown(s->sim, mode);
    return 1;
  }
  if (s->fd < 0) return 1;
  if (mode != SHUT_RD && s->tls && s->tls_ops) s->tls_ops->shutdown(s);
  shutdown(s->fd, mode);
  return 1;
}

// 'localAddr()' and 'peerAddr()': the socket's own address or its peer's, the host unbracketed
// as receiveFrom gives one, or 5 with the reason, as for a UDP socket never connected or a
// stream whose peer reset it. A socket on a path has neither, so it gives "" and port 0.
int32_t fsh_rt_socket_addr(fsh_socket *s, int32_t peer, fsh_str **host, int64_t *port, fsh_str **error) {
  if (s->sim) {
    if (s->sim->is_unix) {
      *host = fsh_rt_str_from_cstring("");
      *port = 0;
      return 1;
    }
    if (s->sim->kind == 2 && peer && !s->sim->udp_connected) {
      errno = ENOTCONN;
      return fsh_io_failed(error, "can't read the peer's address", "getpeername");
    }
    *host = fsh_rt_str_from_cstring(peer ? s->sim->peer_host : s->sim->host);
    *port = peer ? s->sim->peer_port : s->sim->port;
    return 1;
  }
  struct sockaddr_storage at = {0};
  socklen_t size = sizeof at;
  int failed = peer ? getpeername(s->fd, (struct sockaddr *)&at, &size) : getsockname(s->fd, (struct sockaddr *)&at, &size);
  if (failed < 0) return fsh_io_failed(error, peer ? "can't read the peer's address" : "can't read the socket's address", peer ? "getpeername" : "getsockname");
  char text[INET6_ADDRSTRLEN] = "";
  int v6 = at.ss_family == AF_INET6;
  *port = 0;
  if (v6 || at.ss_family == AF_INET) {
    inet_ntop(at.ss_family, v6 ? (void *)&((struct sockaddr_in6 *)&at)->sin6_addr : (void *)&((struct sockaddr_in *)&at)->sin_addr, text, sizeof text);
    *port = ntohs(v6 ? ((struct sockaddr_in6 *)&at)->sin6_port : ((struct sockaddr_in *)&at)->sin_port);
  }
  *host = fsh_rt_str_from_cstring(text);
  return 1;
}

int64_t fsh_rt_tcp_port(fsh_socket *s) {
  if (s->sim) return (int64_t)s->sim->port;
  struct sockaddr_storage at = {0};
  socklen_t size = sizeof at;
  if (getsockname(s->fd, (struct sockaddr *)&at, &size) < 0) return -1;
  if (at.ss_family != AF_INET && at.ss_family != AF_INET6) return 0;
  return ntohs(at.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&at)->sin6_port : ((struct sockaddr_in *)&at)->sin_port);
}

// Polls 'accept()': a new connection, a wait for one, or 5 with the reason.
// A client that gave up before it was accepted is skipped, as servers expect.
int32_t fsh_rt_tcp_accept(fsh_socket *listener, fsh_task *task, fsh_socket **out, fsh_str **message) {
  if (listener->sim) {
    fsh_sim_sock *l = listener->sim;
    if (l->accept_count > 0) {
      *out = l->accept_q[l->accept_head];
      l->accept_head = (l->accept_head + 1) % l->accept_cap;
      l->accept_count--;
      if (listener->tls && !listener->tls_ops->accepted(listener, *out)) {
        fsh_rt_socket_release(*out);
        *out = NULL;
        return fsh_io_parts(message, "can't start TLS on a new connection", "ENOMEM", "accept", NULL);
      }
      return 1;
    }
    if (l->closed) {
      errno = EBADF;
      return fsh_io_failed(message, "can't accept a connection", "accept");
    }
    fsh_wait_on(&l->waiters, task, listener);
    fsh_task_wait(task, "tcp.accept", 0);
    return 0;
  }
  int fd;
  struct sockaddr_storage from = {0};
  socklen_t size = sizeof from;
  while ((fd = FSH_ACCEPT(listener->fd, (struct sockaddr *)&from, &size)) < 0 && (errno == EINTR || errno == ECONNABORTED || errno == EPROTO)) size = sizeof from;
  if (fd >= 0) {
    if (from.ss_family == AF_INET || from.ss_family == AF_INET6) fsh_tcp_prompt(fd); // not a Unix socket
    *out = fsh_socket_new(fd);
    if (listener->tls && !listener->tls_ops->accepted(listener, *out)) {
      fsh_rt_socket_release(*out);
      return fsh_io_parts(message, "can't start TLS on a new connection", "ENOMEM", "accept", NULL);
    }
    return 1;
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    fsh_io_wait(listener->fd, 0, task);
    fsh_task_wait(task, "tcp.accept", 0);
    return 0;
  }
  return fsh_io_failed(message, "can't accept a connection", "accept");
}

// Unlinks and returns the deadline entry for (task, waiter, writing) on s, or NULL if none exists.
static fsh_sock_deadline *fsh_socket_deadline_take(fsh_socket *s, fsh_task *task, const void *waiter, int32_t writing) {
  pthread_mutex_t *lock = fsh_deadline_lock_of(s);
  pthread_mutex_lock(lock);
  fsh_sock_deadline **at = &s->deadlines;
  fsh_sock_deadline *found = NULL;
  while (*at) {
    if ((*at)->task == task && (*at)->waiter == waiter && (*at)->writing == writing) {
      found = *at;
      *at = found->next;
      found->next = NULL;
      break;
    }
    at = &(*at)->next;
  }
  pthread_mutex_unlock(lock);
  return found;
}

// A task's wait on a socket was aborted, a write's or one that reads, accepts or connects: it is no
// longer woken when the socket is ready, and that waiter's deadline for that direction is dropped.
// A connect aborted before its first poll has no socket yet. The task may wait on the same socket
// elsewhere, as in a Promise.all of a write and a read or two concurrent reads; all of its reactor
// waits go and the task is polled again for the remaining waiters to re-register with their intact
// deadlines.
void fsh_rt_socket_leave(fsh_socket *s, fsh_task *task, const void *waiter, int32_t writing) {
  if (!s) return;
  fsh_connect_untimed(s, task);
  fsh_sock_deadline *d = fsh_socket_deadline_take(s, task, waiter, writing);
  if (d) {
    fsh_timer_cancel(task, d, NULL);
    fsh_rt_free(d);
  }
  int32_t count = 0;
  if (s->sim) {
    fsh_waiters *w = &s->sim->waiters;
    for (fsh_waiter *n = w->head; n;) {
      fsh_waiter *next = n->next;
      if (n->task == task) {
        fsh_waiter_out(w, n, NULL);
        count++;
      }
      n = next;
    }
  } else {
    pthread_mutex_t *lock = fsh_io_lock_of(s->fd);
    pthread_mutex_lock(lock);
    fsh_interests *in = fsh_io_interests(s->fd, 0);
    for (int32_t i = 0; in && i < in->count;) {
      if (in->items[i].task != task) { i++; continue; }
      count++;
      in->items[i] = in->items[--in->count];
    }
    pthread_mutex_unlock(lock);
  }
  if (count > 0) fsh_rt_wake(task);
  for (int32_t i = 0; i < count; i++) fsh_task_release(task);
}

// 'setNoDelay(on)', 'setKeepAlive(on, initialDelay)', 'setReadTimeout(ms)' and 'setWriteTimeout(ms)'
// on a TcpStream, numbered from 0 in that order, as Node's and Rust's set them: a keepalive's
// first probe after initialDelay ms, rounded up to whole seconds, or the system's when it is 0; a
// timeout of 0 for none. A simulated stream has no options to set but its timeouts.
int32_t fsh_rt_tcp_option(fsh_socket *s, int32_t which, int64_t value, int64_t extra, fsh_str **message) {
  if (which >= 2) {
    if (value < 0) return fsh_io_parts(message, "a timeout is a number of milliseconds, or 0 for none", "EINVAL", "setsockopt", NULL);
    int64_t ns = value > INT64_MAX / 1000000 ? INT64_MAX : value * 1000000;
    if (which == 2) s->read_timeout = ns;
    else s->write_timeout = ns;
    return 1;
  }
  if (s->sim) return 1;
  int on = value != 0;
  if (which == 0) return setsockopt(s->fd, IPPROTO_TCP, TCP_NODELAY, (const void *)&on, sizeof on) == 0 ? 1 : fsh_io_failed(message, "can't set no-delay", "setsockopt");
  if (extra < 0) return fsh_io_parts(message, "a keepalive's initial delay is a number of milliseconds, or 0 for the system's", "EINVAL", "setsockopt", NULL);
#ifdef SO_KEEPALIVE
  if (setsockopt(s->fd, SOL_SOCKET, SO_KEEPALIVE, (const void *)&on, sizeof on) != 0) return fsh_io_failed(message, "can't set keepalive", "setsockopt");
#else
  return fsh_io_parts(message, "this system has no TCP keepalive", "ENOSYS", "setsockopt", NULL);
#endif
  if (!on || extra == 0) return 1;
  int64_t whole = extra / 1000 + (extra % 1000 != 0);
  int seconds = whole > INT32_MAX ? INT32_MAX : (int)whole;
#if defined(TCP_KEEPIDLE)
  if (setsockopt(s->fd, IPPROTO_TCP, TCP_KEEPIDLE, (const void *)&seconds, sizeof seconds) != 0) return fsh_io_failed(message, "can't set keepalive's initial delay", "setsockopt");
#elif defined(TCP_KEEPALIVE)
  if (setsockopt(s->fd, IPPROTO_TCP, TCP_KEEPALIVE, (const void *)&seconds, sizeof seconds) != 0) return fsh_io_failed(message, "can't set keepalive's initial delay", "setsockopt");
#endif
  return 1;
}

// Non-blocking check that an idle kept stream is still open with nothing waiting to be read.
_Bool fsh_rt_tcp_quiet(fsh_socket *s) {
  if (!s) return 0;
  if (s->tls) return s->tls_ops && s->tls_ops->quiet ? s->tls_ops->quiet(s) != 0 : 0;
  if (s->sim) {
    fsh_sim_sock *st = s->sim;
    return !st->closed && !st->peer_reset && !st->peer_eof && st->peer != NULL && st->rx_len == 0;
  }
  if (s->fd < 0) return 0;
  char b;
  ssize_t n;
#ifdef MSG_DONTWAIT
  do {
    n = recv(s->fd, &b, 1, MSG_PEEK | MSG_DONTWAIT);
  } while (n < 0 && errno == EINTR);
#else
  n = recv(s->fd, &b, 1, MSG_PEEK);
#endif
#ifdef _WIN32
  return n < 0 && WSAGetLastError() == WSAEWOULDBLOCK;
#else
  return n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK);
#endif
}

// A read or write past its stream's timeout fails with ETIMEDOUT, as Rust's set_read_timeout makes
// a blocking one fail: its first wait records a per-(task, waiter, direction) deadline and a timer
// to wake the task by it, and a poll past the deadline leaves the socket's waiters. r is the poll's
// outcome, 0 while it waits; once it is done the timer is taken off.
static int32_t fsh_socket_timed(fsh_socket *s, int32_t r, int64_t timeout, int32_t writing, fsh_task *task, const void *waiter, const char *doing, const char *call, fsh_str **message) {
  if (r != 0 || !timeout) {
    fsh_sock_deadline *d = fsh_socket_deadline_take(s, task, waiter, writing);
    if (d) {
      fsh_timer_cancel(task, d, NULL);
      fsh_rt_free(d);
    }
    return r;
  }
  int64_t now = fsh_now();
  pthread_mutex_t *lock = fsh_deadline_lock_of(s);
  pthread_mutex_lock(lock);
  fsh_sock_deadline *d = s->deadlines;
  while (d && (d->task != task || d->waiter != waiter || d->writing != writing)) d = d->next;
  if (!d) {
    d = fsh_rt_alloc(sizeof(fsh_sock_deadline));
    d->task = task;
    d->waiter = waiter;
    d->writing = writing;
    d->deadline = timeout > INT64_MAX - now ? INT64_MAX : now + timeout;
    d->next = s->deadlines;
    s->deadlines = d;
    int64_t until = d->deadline;
    pthread_mutex_unlock(lock);
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timer_add(until, task, NULL, d);
    return 0;
  }
  int64_t until = d->deadline;
  pthread_mutex_unlock(lock);
  if (now < until) return 0;
  d = fsh_socket_deadline_take(s, task, waiter, writing);
  if (d) {
    fsh_timer_cancel(task, d, NULL);
    fsh_rt_free(d);
  }
  // The cancel gave up the timer's reference to the task; the poll still holds its own.
  FSH_ANALYZER_MEANT fsh_rt_socket_leave(s, task, waiter, writing);
  errno = ETIMEDOUT;
  return fsh_io_failed(message, doing, call);
}

// Polls 'read(max)': up to max bytes, none at the end of the stream, a wait, or 5 with the reason.
static int32_t fsh_tcp_read_once(fsh_socket *s, int64_t max, fsh_task *task, fsh_array *out, fsh_str **message) {
  if (max < 1) {
    char text[96];
    snprintf(text, sizeof text, "'read' needs room for at least 1 byte, not %lld", (long long)max);
    return fsh_io_parts(message, text, "EINVAL", "read", NULL);
  }
  if (s->tls) {
    int32_t r = s->tls_ops->read(s, max, task, out, message);
    if (r == 0) fsh_task_wait(task, "tcp.read", 0);
    return r;
  }
  if (s->sim) {
    fsh_sim_sock *st = s->sim;
    if (st->rx_len > 0) {
      int64_t n = st->rx_len < max ? st->rx_len : max;
      char *data = fsh_rt_alloc(n);
      memcpy(data, st->rx + st->rx_head, (size_t)n);
      st->rx_head += n;
      st->rx_len -= n;
      if (st->rx_len == 0) st->rx_head = 0;
      *out = (fsh_array){ data, n, n };
      return 1;
    }
    if (st->peer_reset) {
      errno = ECONNRESET;
      return fsh_io_failed(message, "can't read", "read");
    }
    if (st->peer_eof || !st->peer) {
      *out = (fsh_array){ NULL, 0, 0 };
      return 1;
    }
    fsh_wait_on(&st->waiters, task, s);
    fsh_task_wait(task, "tcp.read", 0);
    return 0;
  }
  // Received onto the stack, so the array holds just what came, however much room was asked for.
  char buffer[65536];
  ssize_t n = recv(s->fd, buffer, (size_t)(max < (int64_t)sizeof buffer ? max : (int64_t)sizeof buffer), 0);
  if (n > 0) {
    char *data = fsh_rt_alloc(n);
    memcpy(data, buffer, n);
    *out = (fsh_array){data, n, n};
    return 1;
  }
  if (n == 0) {
    *out = (fsh_array){NULL, 0, 0};
    return 1;
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
    fsh_io_wait(s->fd, 0, task);
    fsh_task_wait(task, "tcp.read", 0);
    return 0;
  }
  return fsh_io_failed(message, "can't read", "read");
}

int32_t fsh_rt_tcp_read(fsh_socket *s, int64_t max, fsh_task *task, const void *waiter, fsh_array *out, fsh_str **message) {
  int32_t r = fsh_tcp_read_once(s, max, task, out, message);
  return fsh_socket_timed(s, r, s->read_timeout, 0, task, waiter, "can't read", "read", message);
}

// Polls 'write(bytes)': sends what is left past *written, waiting while the socket is full.
static int32_t fsh_tcp_write_once(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, fsh_str **message) {
  if (s->tls) {
    int32_t r = s->tls_ops->write(s, bytes, written, task, message);
    if (r == 0) fsh_task_wait(task, "tcp.write", 0);
    return r;
  }
  if (s->sim) {
    fsh_sim_sock *st = s->sim;
    if (st->closed || st->peer_reset) {
      errno = ECONNRESET;
      return fsh_io_failed(message, "can't write", "write");
    }
    if (!st->peer || st->peer->closed || st->wr_shut) {
      errno = EPIPE;
      return fsh_io_failed(message, "can't write", "write");
    }
    if (*written < bytes->length) {
      int64_t len = bytes->length - *written;
      const char *sh = st->is_unix ? st->unix_path : st->host;
      const char *ph = st->peer->is_unix ? st->peer->unix_path : st->peer->host;
      int64_t at = fsh_sim_next_deliver_at_for(st, sh, st->port, ph, st->peer->port);
      int part = fsh_sim_is_partitioned(sh, st->port, ph, st->peer->port);
      if (part) {
        if (part == 1) {
          st->peer_reset = 1;
          fsh_sim_sock_retain(st->peer);
          fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_RESET, 0, st->peer, NULL, NULL, 0, "", 0 });
        }
        errno = EHOSTUNREACH;
        return fsh_io_failed(message, "can't write", "write");
      }
      if (fsh_sim_should_drop_for(sh, st->port, ph, st->peer->port)) {
        st->peer_reset = 1;
        fsh_sim_sock_retain(st->peer);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_RESET, 0, st->peer, NULL, NULL, 0, "", 0 });
        errno = ECONNRESET;
        return fsh_io_failed(message, "can't write", "write");
      }
      uint8_t *buf = fsh_xmalloc((size_t)len);
      memcpy(buf, bytes->data + *written, (size_t)len);
      fsh_sim_sock_retain(st->peer);
      fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_DATA, 0, st->peer, NULL, buf, len, "", 0 });
      *written = bytes->length;
    }
    return 1;
  }
  while (*written < bytes->length) {
#ifdef MSG_NOSIGNAL
    ssize_t n = send(s->fd, bytes->data + *written, (size_t)(bytes->length - *written), MSG_NOSIGNAL);
#else
    ssize_t n = send(s->fd, bytes->data + *written, (size_t)(bytes->length - *written), 0);
#endif
    if (n >= 0) {
      *written += n;
      continue;
    }
    if (errno == EINTR) continue;
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      fsh_io_wait(s->fd, 1, task);
      fsh_task_wait(task, "tcp.write", 0);
      return 0;
    }
    return fsh_io_failed(message, "can't write", "write");
  }
  return 1;
}

int32_t fsh_rt_tcp_write(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, const void *waiter, fsh_str **message) {
  int32_t r = fsh_tcp_write_once(s, bytes, written, task, message);
  return fsh_socket_timed(s, r, s->write_timeout, 1, task, waiter, "can't write", "write", message);
}

// Starts connecting a new socket to an address, into *socket_at, or 5 with the reason.
static int32_t fsh_connect_start(fsh_socket **socket_at, struct sockaddr_storage *at, fsh_str **message) {
  int fd = socket(at->ss_family, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) return fsh_io_failed(message, "can't make a socket", "socket");
  fsh_tcp_prompt(fd);
  *socket_at = fsh_socket_new(fd);
  // Interrupted, it goes on connecting all the same.
  if (connect(fd, (struct sockaddr *)at, FSH_ADDRESS_SIZE(at)) < 0 && errno != EINPROGRESS && errno != EINTR) return fsh_io_failed(message, "can't connect", "connect");
  return 0;
}

// RFC 8305's Connection Attempt Delay: how long an address with others after it is given.
#define FSH_ATTEMPT_DELAY 250000000

// Starts connecting to a lookup's addresses from the n-th on, in place of the socket at
// *socket_at, skipping those that fail at once. The socket keeps the job, so a connect that fails
// later, or isn't done by its deadline, moves on to the next; with none left, 5 with the last
// one's reason. The last address has no deadline but the system's.
static int32_t fsh_connect_from(fsh_socket **socket_at, fsh_file_job *job, int32_t n, int64_t port, fsh_task *task, fsh_str **message) {
  int32_t count = (int32_t)(job->data.length / sizeof(struct sockaddr_storage));
  for (; n < count; n++) {
    fsh_rt_socket_release(*socket_at);
    *socket_at = NULL;
    struct sockaddr_storage *at = (struct sockaddr_storage *)job->data.data + n;
    fsh_address_port(at, port);
    fsh_str *skipped[4] = { NULL };
    if (!fsh_connect_start(socket_at, at, n + 1 < count ? skipped : message)) {
      (*socket_at)->lookup = job;
      (*socket_at)->tried = n;
      if (n + 1 < count) {
        (*socket_at)->deadline = fsh_now() + FSH_ATTEMPT_DELAY;
        __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
        fsh_timer_add((*socket_at)->deadline, task, NULL, *socket_at);
      }
      return 0;
    }
    for (int i = 0; i < 4; i++) fsh_rt_str_release(skipped[i]);
  }
  fsh_rt_file_job_release(job);
  return 5;
}

// Polls 'TcpStream.connect(host, port)': the frame keeps the socket while it connects; once
// writable, the connection either stands, moving the socket out, or failed. A host that isn't an
// IP address is looked up on the blocking pool first, the socket waiting with no descriptor; a
// connect dropped mid-lookup leaves the job to the pool's thread, which drops its result. Each
// address is tried in turn until one connects, an attempt not done in 250 ms abandoned for the
// next. ponytail: sequential Happy Eyeballs; RFC 8305 keeps the slow attempt going alongside the
// next, so a slow but working first address can lose to the second here.
int32_t fsh_rt_tcp_connect(fsh_socket **socket_at, fsh_str *host, int64_t port, fsh_task *task, fsh_socket **out, fsh_str **message) {
  fsh_sim_init();
  if (fsh_sim_active) {
    fsh_socket *s = *socket_at;
    if (!s) {
      char target_host[64];
      char *raw_host = fsh_rt_str_cstring(host);
      int is_localhost = raw_host && strcmp(raw_host, "localhost") == 0;
      fsh_rt_free(raw_host);
      if (!fsh_sim_normalize_host(host, port, target_host, 1, message)) return 5;
      fsh_sim_sock *l = port > 0 ? fsh_sim_listener_find(target_host, (uint16_t)port) : NULL;
      if (!l && is_localhost && port > 0) {
        fsh_sim_sock *l6 = fsh_sim_listener_find("::1", (uint16_t)port);
        if (l6) {
          l = l6;
          snprintf(target_host, sizeof target_host, "::1");
        }
      }
      int target_v6 = strchr(target_host, ':') != NULL;
      const char *node_ip = (fsh_current && fsh_current->sim_node_ip[0]) ? fsh_current->sim_node_ip
                          : (fsh_sim_root_ip[0] ? fsh_sim_root_ip : NULL);
      const char *local_host = target_v6 ? "::1" : "127.0.0.1";
      if (node_ip && ((strchr(node_ip, ':') != NULL) == target_v6)) {
        local_host = node_ip;
      }
      uint16_t local_port = fsh_sim_alloc_port(local_host);
      if (local_port == 0) {
        errno = EADDRNOTAVAIL;
        return fsh_io_failed(message, "can't connect", "connect");
      }
      s = *socket_at = fsh_sim_socket_new(1, local_host, local_port);
      fsh_sim_sock *cli = s->sim;
      snprintf(cli->peer_host, sizeof cli->peer_host, "%s", target_host);
      cli->peer_port = (uint16_t)port;
      cli->connect_state = 1;
      int64_t delay_ns = fsh_sim_sample_delay_ns_for(cli->host, cli->port, target_host, (uint16_t)port);
      int64_t at = fsh_sim_now_ns + delay_ns;
      int64_t min_fail_at = fsh_sim_now_ns > INT64_MAX - 1000000LL ? INT64_MAX : fsh_sim_now_ns + 1000000LL;
      int part = l && (fsh_sim_is_partitioned(cli->host, cli->port, l->host, l->port) || fsh_sim_is_partitioned(cli->host, cli->port, target_host, (uint16_t)port));
      if (!l) {
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_CONN_FAIL, ECONNREFUSED, cli, NULL, NULL, 0, "", 0 });
      } else if (part) {
        int64_t fail_at = delay_ns > 0 ? at : min_fail_at;
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ fail_at, 0, FSH_SIM_EV_CONN_FAIL, EHOSTUNREACH, cli, NULL, NULL, 0, "", 0 });
      } else if (fsh_sim_should_drop_for(cli->host, cli->port, target_host, (uint16_t)port)) {
        int64_t fail_at = delay_ns > 0 ? at : min_fail_at;
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ fail_at, 0, FSH_SIM_EV_CONN_FAIL, ECONNRESET, cli, NULL, NULL, 0, "", 0 });
      } else {
        fsh_socket *srv_sock = fsh_sim_socket_new(1, target_host, l->port);
        fsh_sim_sock *srv = srv_sock->sim;
        snprintf(srv->peer_host, sizeof srv->peer_host, "%s", cli->host);
        srv->peer_port = cli->port;
        srv->connect_state = 0;
        cli->peer = srv;
        fsh_sim_sock_retain(srv);
        srv->peer = cli;
        fsh_sim_sock_retain(cli);
        fsh_sim_sock_retain(l);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_ACCEPT, 0, l, srv_sock, NULL, 0, "", 0 });
      }
      fsh_wait_on(&cli->waiters, task, s);
      fsh_task_wait(task, "tcp.connect", 0);
      return 0;
    }
    fsh_sim_sock *cli = s->sim;
    if (cli->connect_state == 1) {
      fsh_wait_on(&cli->waiters, task, s);
      fsh_task_wait(task, "tcp.connect", 0);
      return 0;
    }
    if (cli->connect_state == 2) {
      errno = cli->connect_errno;
      return fsh_io_failed(message, "can't connect", "connect");
    }
    *out = s;
    *socket_at = NULL;
    return 1;
  }
  fsh_socket *s = *socket_at;
  if (!s) {
    struct sockaddr_storage at = {0};
    if (fsh_address(host, port, &at, NULL)) {
      if (fsh_connect_start(socket_at, &at, message)) return 5;
    } else {
      char *name = fsh_rt_str_cstring(host);
      if (port < 0 || port > 65535 || !name) {
        fsh_rt_free(name);
        fsh_address(host, port, &at, message);
        return 5;
      }
      fsh_file_job *job = fsh_rt_alloc(sizeof(fsh_file_job));
      memset(job, 0, sizeof *job);
      job->refs = 2;
      job->op = 2;
      job->path = name;
      __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
      job->task = task;
      s = *socket_at = fsh_rt_alloc(sizeof(fsh_socket));
      memset(s, 0, sizeof *s);
      s->count = 1;
      s->fd = -1;
      s->lookup = job;
      fsh_pool_submit(job);
      fsh_task_wait(task, "dns", 0);
      return 0;
    }
  } else if (s->fd < 0) {
    fsh_file_job *job = s->lookup;
    if (!fsh_job_done(job, task)) {
      fsh_task_wait(task, "dns", 0);
      return 0;
    }
    if (job->error) {
      // A name with no address is ENOTFOUND, a resolver that couldn't answer EAI_AGAIN.
      const char *code = job->error == EAI_AGAIN ? "EAI_AGAIN" : "ENOTFOUND";
      size_t size = strlen(job->path) + 32;
      char *text = fsh_rt_alloc(size);
      snprintf(text, size, "getaddrinfo %s %s", code, job->path);
      fsh_io_parts(message, text, code, "getaddrinfo", NULL);
      fsh_rt_free(text);
      return 5;
    }
    s->lookup = NULL;
    if (fsh_connect_from(socket_at, job, 0, port, task, message)) return 5;
  }
  for (;;) {
    s = *socket_at;
    int error = 0;
    socklen_t size = sizeof error;
    getsockopt(s->fd, SOL_SOCKET, SO_ERROR, &error, &size);
    if (!error) {
      struct sockaddr_storage peer = {0};
      socklen_t peer_size = sizeof peer;
      if (getpeername(s->fd, (struct sockaddr *)&peer, &peer_size) == 0) break;
      // Kept before reading the clock, which may set errno on its own.
      int failed = errno;
      if (failed == ENOTCONN && (!s->deadline || fsh_now() < s->deadline)) {
        fsh_io_wait(s->fd, 1, task);
        fsh_task_wait(task, "tcp.connect", 0);
        return 0;
      }
      // Past its deadline the attempt gives way to the next address. A refusal that lands after
      // SO_ERROR was read shows on macOS as getpeername's EINVAL, with SO_ERROR holding the reason.
      error = failed == ENOTCONN ? ETIMEDOUT : failed;
      int late = 0;
      getsockopt(s->fd, SOL_SOCKET, SO_ERROR, &late, &size);
      if (late) error = late;
    }
    fsh_connect_untimed(s, task);
    fsh_file_job *job = s->lookup;
    if (!job || (int64_t)(s->tried + 1) * (int64_t)sizeof(struct sockaddr_storage) >= job->data.length) {
      errno = error;
      return fsh_io_failed(message, "can't connect", "connect");
    }
    s->lookup = NULL;
    if (fsh_connect_from(socket_at, job, s->tried + 1, port, task, message)) return 5;
  }
  fsh_connect_untimed(s, task);
  fsh_rt_file_job_release(s->lookup);
  s->lookup = NULL;
  *out = s;
  *socket_at = NULL;
  return 1;
}

// A socket call's failure on a path, which the IoError names.
static int32_t fsh_unix_failed(fsh_str **message, const char *doing, const char *syscall, const char *path) {
  int32_t failed = fsh_io_failed(message, doing, syscall);
  message[3] = fsh_rt_str_from_cstring(path);
  return failed;
}

// A socket path as an address, or NULL with the reason in message. Abstract names start with a
// NUL byte, so they are refused with every other path holding one.
static char *fsh_unix_address(fsh_str *path, struct sockaddr_un *at, const char *syscall, fsh_str **message) {
  char *text = fsh_rt_str_cstring(path);
  char reason[160];
  reason[0] = 0;
  if (!text) snprintf(reason, sizeof reason, "a socket path can't hold a NUL byte; abstract socket names aren't supported");
  else if (!text[0]) snprintf(reason, sizeof reason, "the socket path is empty");
  else if (strlen(text) >= sizeof at->sun_path) snprintf(reason, sizeof reason, "the socket path is %zu bytes, but the system takes at most %zu", strlen(text), sizeof at->sun_path - 1);
  if (reason[0]) {
    fsh_io_parts(message, reason, text && text[0] ? "ENAMETOOLONG" : "EINVAL", syscall, text);
    fsh_rt_free(text);
    return NULL;
  }
  memset(at, 0, sizeof *at);
  at->sun_family = AF_UNIX;
  memcpy(at->sun_path, text, strlen(text));
  return text;
}

// 'UnixListener.bind(path)': listening at once, or 5 with the reason. A file already at the path
// is the system's EADDRINUSE: it is never removed to make room.
int32_t fsh_rt_unix_bind(fsh_str *path, fsh_socket **out, fsh_str **message) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    struct sockaddr_un at;
    char *text = fsh_unix_address(path, &at, "listen", message);
    if (!text) return 5;
    int64_t ino = 0;
    int r = fsh_sim_fs_mksock_c(text, 0755, &ino);
    if (r < 0) {
      errno = -r;
      int32_t failed = fsh_unix_failed(message, "can't listen there", "listen", text);
      fsh_rt_free(text);
      return failed;
    }
    *out = fsh_sim_socket_new(0, "", 0);
    (*out)->sim->is_unix = 1;
    (*out)->sim->unix_ino = ino;
    snprintf((*out)->sim->unix_path, sizeof (*out)->sim->unix_path, "%s", text);
    fsh_sim_listener_add((*out)->sim);
    fsh_rt_free(text);
    return 1;
  }
  struct sockaddr_un at;
  char *text = fsh_unix_address(path, &at, "listen", message);
  if (!text) return 5;
  int activated = fsh_activated_listener(0, text);
  if (activated >= 0) {
    fsh_rt_free(text);
    *out = fsh_socket_new(activated);
    return 1;
  }
  int fd = socket(AF_UNIX, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  int32_t failed = 0;
  if (fd < 0) failed = fsh_unix_failed(message, "can't make a socket", "socket", text);
  else if (bind(fd, (struct sockaddr *)&at, sizeof at) < 0 || listen(fd, 4096) < 0) {
    failed = fsh_unix_failed(message, "can't listen there", "listen", text);
    close(fd);
  }
  fsh_rt_free(text);
  if (failed) return failed;
  *out = fsh_socket_new(fd);
  return 1;
}

// Polls 'UnixStream.connect(path)': the frame keeps the socket while it connects. A listener with
// a full backlog is the system's EAGAIN on Linux, given as is.
int32_t fsh_rt_unix_connect(fsh_socket **socket_at, fsh_str *path, fsh_task *task, fsh_socket **out, fsh_str **message) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    struct sockaddr_un at;
    char *text = fsh_unix_address(path, &at, "connect", message);
    if (!text) return 5;
    fsh_socket *s = *socket_at;
    if (!s) {
      int64_t ino = 0;
      int r = fsh_sim_fs_sock_ino_c(text, &ino);
      if (r < 0) {
        errno = -r;
        int32_t failed = fsh_unix_failed(message, "can't connect", "connect", text);
        fsh_rt_free(text);
        return failed;
      }
      fsh_sim_sock *l = fsh_sim_unix_listener_find(ino);
      s = *socket_at = fsh_sim_socket_new(1, "", 0);
      fsh_sim_sock *cli = s->sim;
      cli->is_unix = 1;
      cli->unix_ino = ino;
      snprintf(cli->unix_path, sizeof cli->unix_path, "%s", text);
      cli->connect_state = 1;
      int64_t delay_ns = fsh_sim_sample_delay_ns();
      int64_t deliver_at = delay_ns > INT64_MAX - fsh_sim_now_ns ? INT64_MAX : fsh_sim_now_ns + delay_ns;
      int64_t min_fail_at = fsh_sim_now_ns > INT64_MAX - 1000000LL ? INT64_MAX : fsh_sim_now_ns + 1000000LL;
      int part = l && fsh_sim_is_partitioned(cli->unix_path, 0, l->unix_path, 0);
      if (!l) {
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ deliver_at, 0, FSH_SIM_EV_CONN_FAIL, ECONNREFUSED, cli, NULL, NULL, 0, "", 0 });
      } else if (part) {
        int64_t fail_at = delay_ns > 0 ? deliver_at : min_fail_at;
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ fail_at, 0, FSH_SIM_EV_CONN_FAIL, EHOSTUNREACH, cli, NULL, NULL, 0, "", 0 });
      } else if (fsh_sim_should_drop()) {
        int64_t fail_at = delay_ns > 0 ? deliver_at : min_fail_at;
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ fail_at, 0, FSH_SIM_EV_CONN_FAIL, ECONNRESET, cli, NULL, NULL, 0, "", 0 });
      } else {
        fsh_socket *srv_sock = fsh_sim_socket_new(1, "", 0);
        fsh_sim_sock *srv = srv_sock->sim;
        srv->is_unix = 1;
        srv->unix_ino = ino;
        snprintf(srv->unix_path, sizeof srv->unix_path, "%s", l->unix_path);
        srv->connect_state = 0;
        cli->peer = srv;
        fsh_sim_sock_retain(srv);
        srv->peer = cli;
        fsh_sim_sock_retain(cli);
        fsh_sim_sock_retain(l);
        fsh_sim_event_push((fsh_sim_event){ deliver_at, 0, FSH_SIM_EV_ACCEPT, 0, l, srv_sock, NULL, 0, "", 0 });
      }
      fsh_wait_on(&cli->waiters, task, s);
      fsh_task_wait(task, "unix.connect", 0);
      fsh_rt_free(text);
      return 0;
    }
    fsh_sim_sock *cli = s->sim;
    if (cli->connect_state == 1) {
      fsh_wait_on(&cli->waiters, task, s);
      fsh_task_wait(task, "unix.connect", 0);
      fsh_rt_free(text);
      return 0;
    }
    if (cli->connect_state == 2) {
      errno = cli->connect_errno;
      int32_t failed = fsh_unix_failed(message, "can't connect", "connect", text);
      fsh_rt_free(text);
      return failed;
    }
    fsh_rt_free(text);
    *out = s;
    *socket_at = NULL;
    return 1;
  }
  fsh_socket *s = *socket_at;
  struct sockaddr_un at;
  char *text = fsh_unix_address(path, &at, "connect", message);
  if (!text) return 5;
  int32_t failed = 0;
  if (!s) {
    int fd = socket(AF_UNIX, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
    if (fd < 0) failed = fsh_unix_failed(message, "can't make a socket", "socket", text);
    else {
      s = *socket_at = fsh_socket_new(fd);
      if (connect(fd, (struct sockaddr *)&at, sizeof at) < 0) {
        if (errno == EINPROGRESS || errno == EINTR) {
          fsh_io_wait(fd, 1, task);
          fsh_task_wait(task, "unix.connect", 0);
          fsh_rt_free(text);
          return 0;
        }
        failed = fsh_unix_failed(message, "can't connect", "connect", text);
      }
    }
  } else {
    int error = 0;
    socklen_t size = sizeof error;
    getsockopt(s->fd, SOL_SOCKET, SO_ERROR, &error, &size);
    if (error) {
      errno = error;
      failed = fsh_unix_failed(message, "can't connect", "connect", text);
    }
  }
  fsh_rt_free(text);
  if (failed) return failed;
  *out = s;
  *socket_at = NULL;
  return 1;
}

// serve's socket file, removed once it stops listening.
void fsh_rt_unix_unlink(fsh_str *path) {
  char *text = fsh_rt_str_cstring(path);
  if (text) {
    if (FSH_VIRTUAL) (void)fsh_sim_fs_unlink_c(text);
    else unlink(text);
  }
  fsh_rt_free(text);
}

// Records the device and inode of a Unix socket path bound by serve, skipping systemd-activated
// descriptors so serve never unlinks a socket it did not create. Returns 1 when out holds
// (dev, ino), or 0 otherwise.
int32_t fsh_rt_unix_inode(const char *path, int64_t *out) {
  if (!path || !path[0]) return 0;
  if (FSH_VIRTUAL) return fsh_sim_fs_lstat_sock_ino_c(path, &out[0], &out[1]);
  for (int fd = 3; fd < 3 + fsh_activated_count; fd++) {
    if (fsh_listening_path(fd, path)) return 0;
  }
  struct stat st;
  if (lstat(path, &st) != 0 || !S_ISSOCK(st.st_mode)) return 0;
  out[0] = (int64_t)st.st_dev;
  out[1] = (int64_t)st.st_ino;
  return 1;
}

// Removes serve's socket file once it stops listening, only when the path still resolves to the
// socket inode (dev, ino) that this server bound there.
void fsh_rt_unix_unlink_inode(const char *path, int64_t dev, int64_t ino) {
  if (!path || !path[0]) return;
  if (FSH_VIRTUAL) {
    int64_t d = 0, i = 0;
    if (fsh_sim_fs_lstat_sock_ino_c(path, &d, &i) && d == dev && i == ino) (void)fsh_sim_fs_unlink_c(path);
    return;
  }
  struct stat st;
  if (lstat(path, &st) == 0 && S_ISSOCK(st.st_mode) && (int64_t)st.st_dev == dev && (int64_t)st.st_ino == ino) unlink(path);
}

// A datagram's address, as fsh_address reads it, with the failing call named; an IPv4 address
// meant for a socket bound to IPv6 is mapped, as "::" takes IPv4 peers too.
static int fsh_udp_address(fsh_socket *s, fsh_str *host, int64_t port, struct sockaddr_storage *at, const char *syscall, fsh_str **message) {
  if (!fsh_address(host, port, at, message)) {
    fsh_rt_str_release(message[2]);
    message[2] = fsh_rt_str_from_cstring(syscall);
    return 0;
  }
  struct sockaddr_storage own = {0};
  socklen_t size = sizeof own;
  if (!s || at->ss_family != AF_INET || getsockname(s->fd, (struct sockaddr *)&own, &size) < 0 || own.ss_family != AF_INET6) return 1;
  struct sockaddr_in v4 = *(struct sockaddr_in *)at;
  struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)at;
  memset(at, 0, sizeof *at);
  v6->sin6_family = AF_INET6;
  v6->sin6_port = v4.sin_port;
  v6->sin6_addr.s6_addr[10] = v6->sin6_addr.s6_addr[11] = 0xff;
  memcpy(&v6->sin6_addr.s6_addr[12], &v4.sin_addr, 4);
  return 1;
}

// 'UdpSocket.bind(host, port)': bound at once, or 5 with the reason.
int32_t fsh_rt_udp_bind(fsh_str *host, int64_t port, fsh_socket **out, fsh_str **message) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    char norm[64];
    if (!fsh_sim_normalize_host(host, port, norm, 0, message)) {
      if (message && message[2]) {
        fsh_rt_str_release(message[2]);
        message[2] = fsh_rt_str_from_cstring("bind");
      }
      return 5;
    }
    uint16_t bound = (uint16_t)port;
    if (bound == 0) {
      bound = fsh_sim_udp_alloc_port(norm);
      if (bound == 0) {
        errno = EADDRNOTAVAIL;
        return fsh_io_failed(message, "can't bind there", "bind");
      }
    } else if (fsh_sim_udp_port_in_use(norm, bound)) {
      errno = EADDRINUSE;
      return fsh_io_failed(message, "can't bind there", "bind");
    }
    *out = fsh_sim_socket_new(2, norm, bound);
    fsh_sim_udp_add((*out)->sim);
    return 1;
  }
  struct sockaddr_storage at = {0};
  if (!fsh_udp_address(NULL, host, port, &at, "bind", message)) return 5;
  int fd = socket(at.ss_family, SOCK_DGRAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) return fsh_io_failed(message, "can't make a socket", "socket");
  int off = 0, room = 0, most = 65536;
  if (at.ss_family == AF_INET6) setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof off);
  // macOS sends no datagram larger than its send buffer, which starts at 9216 bytes: raised so any
  // UDP payload goes, as on Linux.
  socklen_t size = sizeof room;
  if (getsockopt(fd, SOL_SOCKET, SO_SNDBUF, &room, &size) == 0 && room < most) setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &most, sizeof most);
  if (bind(fd, (struct sockaddr *)&at, FSH_ADDRESS_SIZE(&at)) < 0) {
    int32_t failed = fsh_io_failed(message, "can't bind there", "bind");
    close(fd);
    return failed;
  }
  *out = fsh_socket_new(fd);
  return 1;
}

// 'socket.connect(host, port)': only the peer is set, so it never waits.
int32_t fsh_rt_udp_connect(fsh_socket *s, fsh_str *host, int64_t port, fsh_str **message) {
  if (s->sim) {
    char norm[64];
    if (!fsh_sim_normalize_host(host, port, norm, 0, message)) return 5;
    snprintf(s->sim->peer_host, sizeof s->sim->peer_host, "%s", norm);
    s->sim->peer_port = (uint16_t)port;
    s->sim->udp_connected = 1;
    return 1;
  }
  struct sockaddr_storage at = {0};
  if (!fsh_udp_address(s, host, port, &at, "connect", message)) return 5;
  if (connect(s->fd, (struct sockaddr *)&at, FSH_ADDRESS_SIZE(&at)) < 0) return fsh_io_failed(message, "can't connect", "connect");
  return 1;
}

#if !defined(_WIN32) && !defined(__wasi__)
#include <net/if.h>
#endif
#ifndef IPV6_JOIN_GROUP
#define IPV6_JOIN_GROUP IPV6_ADD_MEMBERSHIP
#define IPV6_LEAVE_GROUP IPV6_DROP_MEMBERSHIP
#endif

// A multicast group's join (3) or leave (4), on iface, an interface's IPv4 address for an IPv4
// group and its name for an IPv6 one, or the system's choice when empty.
static int32_t fsh_udp_membership(fsh_socket *s, int32_t which, const char *group, const char *iface, fsh_str **message) {
  const char *doing = which == 3 ? "can't join the multicast group" : "can't leave the multicast group";
  struct in_addr v4;
  struct in6_addr v6;
  if (inet_pton(AF_INET, group, &v4) == 1) {
    struct ip_mreq m;
    memset(&m, 0, sizeof m);
    m.imr_multiaddr = v4;
    m.imr_interface.s_addr = htonl(INADDR_ANY);
    if (iface[0] && inet_pton(AF_INET, iface, &m.imr_interface) != 1) return fsh_io_parts(message, "an IPv4 group's interface is given by its IPv4 address, like \"192.168.1.2\"", "EINVAL", "setsockopt", NULL);
    if (setsockopt(s->fd, IPPROTO_IP, which == 3 ? IP_ADD_MEMBERSHIP : IP_DROP_MEMBERSHIP, (const void *)&m, sizeof m) < 0) return fsh_io_failed(message, doing, "setsockopt");
    return 1;
  }
  if (inet_pton(AF_INET6, group, &v6) == 1) {
    struct ipv6_mreq m;
    memset(&m, 0, sizeof m);
    m.ipv6mr_multiaddr = v6;
#if defined(_WIN32) || defined(__wasi__)
    m.ipv6mr_interface = (unsigned)strtoul(iface, NULL, 10);
#else
    m.ipv6mr_interface = iface[0] ? if_nametoindex(iface) : 0;
#endif
    if (iface[0] && m.ipv6mr_interface == 0) {
      char text[200];
      snprintf(text, sizeof text, "no network interface is named '%.100s'", iface);
      return fsh_io_parts(message, text, "ENODEV", "setsockopt", NULL);
    }
    if (setsockopt(s->fd, IPPROTO_IPV6, which == 3 ? IPV6_JOIN_GROUP : IPV6_LEAVE_GROUP, (const void *)&m, sizeof m) < 0) return fsh_io_failed(message, doing, "setsockopt");
    return 1;
  }
  return fsh_io_parts(message, "a multicast group is an IPv4 or IPv6 address, like \"239.1.2.3\" or \"ff02::1\"", "EINVAL", "setsockopt", NULL);
}

// A UdpSocket's options, set at once: 'setBroadcast(on)' (0), 'setMulticastTtl(hops)' (1),
// 'setMulticastLoop(on)' (2), with value; 'joinMulticast(group, iface)' (3) and
// 'leaveMulticast(group, iface)' (4). Each is set at the level the socket's own family takes,
// IPv6 for one bound to "::". 1 when set, or 5 with the reason.
int32_t fsh_rt_udp_option(fsh_socket *s, int32_t which, int64_t value, fsh_str *group, fsh_str *iface, fsh_str **message) {
  int on = value != 0;
  if (s->sim) {
    if (which == 0) {
      s->sim->udp_broadcast = on;
      return 1;
    }
    if (which == 1) {
      if (value < 0 || value > 255) return fsh_io_parts(message, "a multicast TTL is from 0 to 255", "EINVAL", "setsockopt", NULL);
      s->sim->udp_mcast_ttl = (int32_t)value;
      return 1;
    }
    if (which == 2) {
      s->sim->udp_mcast_loop = on;
      return 1;
    }
    char *g = fsh_rt_str_cstring(group), *i = fsh_rt_str_cstring(iface);
    int32_t done = 1;
    struct in_addr v4;
    struct in6_addr v6;
    if (!g || !i) {
      done = fsh_io_parts(message, "a multicast group or interface holds a NUL byte", "EINVAL", "setsockopt", NULL);
    } else if (inet_pton(AF_INET, g, &v4) == 1) {
      if (i[0] && inet_pton(AF_INET, i, &v4) != 1) done = fsh_io_parts(message, "an IPv4 group's interface is given by its IPv4 address, like \"192.168.1.2\"", "EINVAL", "setsockopt", NULL);
    } else if (inet_pton(AF_INET6, g, &v6) != 1) {
      done = fsh_io_parts(message, "a multicast group is an IPv4 or IPv6 address, like \"239.1.2.3\" or \"ff02::1\"", "EINVAL", "setsockopt", NULL);
    }
    fsh_rt_free(g);
    fsh_rt_free(i);
    return done;
  }
#ifdef SO_BROADCAST
  if (which == 0) return setsockopt(s->fd, SOL_SOCKET, SO_BROADCAST, (const void *)&on, sizeof on) == 0 ? 1 : fsh_io_failed(message, "can't set broadcast", "setsockopt");
#else
  if (which == 0) return fsh_io_parts(message, "this system has no broadcast sockets", "ENOSYS", "setsockopt", NULL);
#endif
  if (which == 1 || which == 2) {
    if (which == 1 && (value < 0 || value > 255)) return fsh_io_parts(message, "a multicast TTL is from 0 to 255", "EINVAL", "setsockopt", NULL);
    struct sockaddr_storage own = {0};
    socklen_t size = sizeof own;
    if (getsockname(s->fd, (struct sockaddr *)&own, &size) < 0) return fsh_io_failed(message, "can't read the socket's address", "getsockname");
    int set;
    if (own.ss_family == AF_INET6) {
      int n = which == 1 ? (int)value : on;
      set = setsockopt(s->fd, IPPROTO_IPV6, which == 1 ? IPV6_MULTICAST_HOPS : IPV6_MULTICAST_LOOP, (const void *)&n, sizeof n);
    } else {
      // BSD takes these as a byte, and Linux takes a byte too.
      unsigned char n = (unsigned char)(which == 1 ? value : on);
      set = setsockopt(s->fd, IPPROTO_IP, which == 1 ? IP_MULTICAST_TTL : IP_MULTICAST_LOOP, (const void *)&n, sizeof n);
    }
    return set == 0 ? 1 : fsh_io_failed(message, which == 1 ? "can't set the multicast TTL" : "can't set multicast loopback", "setsockopt");
  }
  char *g = fsh_rt_str_cstring(group), *i = fsh_rt_str_cstring(iface);
  int32_t done = g && i ? fsh_udp_membership(s, which, g, i, message) : fsh_io_parts(message, "a multicast group or interface holds a NUL byte", "EINVAL", "setsockopt", NULL);
  fsh_rt_free(g);
  fsh_rt_free(i);
  return done;
}

// Polls 'sendTo(bytes, host, port)', or 'send(bytes)' to the connected peer when host is NULL. A
// datagram goes whole or not at all, so there is no partial send to resume.
int32_t fsh_rt_udp_send(fsh_socket *s, fsh_array *bytes, fsh_str *host, int64_t port, fsh_task *task, fsh_str **message) {
  if (s->sim) {
    fsh_sim_sock *st = s->sim;
    if (st->closed || st->kind != 2) {
      errno = EBADF;
      return fsh_io_failed(message, "can't send", "send");
    }
    if (bytes->length < 0) {
      errno = EINVAL;
      return fsh_io_failed(message, "can't send", "send");
    }
    if (bytes->length > 65507) {
      errno = EMSGSIZE;
      return fsh_io_failed(message, "can't send", "send");
    }
    char target_host[64];
    uint16_t target_port = 0;
    if (host) {
      if (!fsh_sim_normalize_host(host, port, target_host, 0, message)) {
        if (message && message[2]) {
          fsh_rt_str_release(message[2]);
          message[2] = fsh_rt_str_from_cstring("send");
        }
        return 5;
      }
      target_port = (uint16_t)port;
    } else {
      if (!st->udp_connected) {
        errno = ENOTCONN;
        return fsh_io_failed(message, "can't send", "send");
      }
      snprintf(target_host, sizeof target_host, "%s", st->peer_host);
      target_port = st->peer_port;
    }
    const char *src_host = st->host;
    int target_v6 = strchr(target_host, ':') != NULL;
    const char *node_ip = (fsh_current && fsh_current->sim_node_ip[0]) ? fsh_current->sim_node_ip
                        : (fsh_sim_root_ip[0] ? fsh_sim_root_ip : NULL);
    if (strcmp(src_host, "0.0.0.0") == 0) {
      src_host = (node_ip && strchr(node_ip, ':') == NULL) ? node_ip : "127.0.0.1";
    } else if (strcmp(src_host, "::") == 0) {
      if (node_ip && ((strchr(node_ip, ':') != NULL) == target_v6)) src_host = node_ip;
      else src_host = target_v6 ? "::1" : "127.0.0.1";
    }
    if (fsh_sim_is_partitioned(st->host, st->port, target_host, target_port) ||
        fsh_sim_is_partitioned(src_host, st->port, target_host, target_port)) {
      return 1;
    }
    if (fsh_sim_should_drop_for(src_host, st->port, target_host, target_port)) return 1;
    fsh_sim_sock *dst = target_port > 0 ? fsh_sim_udp_find(target_host, target_port) : NULL;
    if (!dst) return 1;
    if (fsh_sim_is_partitioned(src_host, st->port, dst->host, dst->port)) return 1;
    int64_t delay_ns = fsh_sim_sample_delay_ns_for(src_host, st->port, target_host, target_port);
    int64_t reorder_ns = fsh_sim_reorder_extra_ns_for(src_host, st->port, target_host, target_port);
    if (reorder_ns > INT64_MAX - delay_ns) delay_ns = INT64_MAX;
    else delay_ns += reorder_ns;
    int64_t at = delay_ns > INT64_MAX - fsh_sim_now_ns ? INT64_MAX : fsh_sim_now_ns + delay_ns;
    uint8_t *copy = NULL;
    if (bytes->length > 0) {
      copy = fsh_xmalloc((size_t)bytes->length);
      memcpy(copy, bytes->data, (size_t)bytes->length);
    }
    fsh_sim_event ev;
    memset(&ev, 0, sizeof ev);
    ev.deliver_at = at;
    ev.kind = FSH_SIM_EV_UDP_DGRAM;
    ev.dst = dst;
    ev.data = copy;
    ev.len = bytes->length;
    snprintf(ev.from_host, sizeof ev.from_host, "%s", src_host);
    ev.from_port = st->port;
    fsh_sim_sock_retain(dst);
    fsh_sim_event_push(ev);
    return 1;
  }
  struct sockaddr_storage at = {0};
  if (host && !fsh_udp_address(s, host, port, &at, "send", message)) return 5;
  for (;;) {
    ssize_t n = host ? sendto(s->fd, bytes->data, (size_t)bytes->length, 0, (struct sockaddr *)&at, FSH_ADDRESS_SIZE(&at)) : send(s->fd, bytes->data, (size_t)bytes->length, 0);
    if (n >= 0) return 1;
    if (errno == EINTR) continue;
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      fsh_io_wait(s->fd, 1, task);
      fsh_task_wait(task, "udp.send", 0);
      return 0;
    }
    return fsh_io_failed(message, "can't send", "send");
  }
}

// Polls 'receiveFrom()' and 'receive()': one datagram's bytes, exactly, and with host not NULL
// the sender's address, unbracketed.
int32_t fsh_rt_udp_receive(fsh_socket *s, fsh_task *task, fsh_array *out, fsh_str **host, int64_t *port, fsh_str **message) {
  if (s->sim) {
    fsh_sim_sock *st = s->sim;
    if (st->udp_count > 0) {
      fsh_sim_dgram d = st->udp_q[st->udp_head];
      st->udp_head = (st->udp_head + 1) % st->udp_cap;
      st->udp_count--;
      char *data = d.len > 0 ? fsh_rt_alloc(d.len) : NULL;
      if (d.len > 0) memcpy(data, d.data, (size_t)d.len);
      free(d.data);
      *out = (fsh_array){ data, d.len, d.len };
      if (host) {
        *host = fsh_rt_str_from_cstring(d.from_host);
        *port = (int64_t)d.from_port;
      }
      return 1;
    }
    if (st->closed) {
      errno = EBADF;
      return fsh_io_failed(message, "can't receive", "recvfrom");
    }
    fsh_wait_on(&st->waiters, task, s);
    fsh_task_wait(task, "udp.receive", 0);
    return 0;
  }
  // 65536 bytes hold the largest UDP payload, so no datagram is cut short.
  char buffer[65536];
  struct sockaddr_storage from = {0};
  for (;;) {
    socklen_t size = sizeof from;
    ssize_t n = recvfrom(s->fd, buffer, sizeof buffer, 0, (struct sockaddr *)&from, &size);
    if (n >= 0) {
      char *data = n ? fsh_rt_alloc(n) : NULL;
      if (n) memcpy(data, buffer, n);
      *out = (fsh_array){data, n, n};
      if (host) {
        char text[INET6_ADDRSTRLEN] = "";
        int v6 = from.ss_family == AF_INET6;
        inet_ntop(from.ss_family, v6 ? (void *)&((struct sockaddr_in6 *)&from)->sin6_addr : (void *)&((struct sockaddr_in *)&from)->sin_addr, text, sizeof text);
        *host = fsh_rt_str_from_cstring(text);
        *port = ntohs(v6 ? ((struct sockaddr_in6 *)&from)->sin6_port : ((struct sockaddr_in *)&from)->sin_port);
      }
      return 1;
    }
    if (errno == EINTR) continue;
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      fsh_io_wait(s->fd, 0, task);
      fsh_task_wait(task, "udp.receive", 0);
      return 0;
    }
    return fsh_io_failed(message, "can't receive", "recvfrom");
  }
}


// dns.lookup: a host name's addresses as text, one per line in the order getaddrinfo gives them,
// IPv4 only for family 4 and IPv6 only for 6. Gives how many, -1 for a name with no address and
// -2 for a resolver that couldn't answer, as Node's ENOTFOUND and EAI_AGAIN. Called on the
// blocking pool; addresses past the buffer's end are left out.
int64_t fsh_rt_dns_lookup(const char *host, int64_t family, char *out, int64_t size) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    if (!host || !out || size <= 0) return -1;
    char sim_ip[64];
    if (fsh_sim_dns_resolve(host, family, sim_ip)) {
      int64_t n = (int64_t)strlen(sim_ip);
      if (n + 1 > size) return -1;
      memcpy(out, sim_ip, (size_t)n + 1);
      return 1;
    }
    if (strcmp(host, "localhost") == 0) {
      const char *lo = family == 6 ? "::1" : "127.0.0.1";
      int64_t n = (int64_t)strlen(lo);
      if (n + 1 > size) return -1;
      memcpy(out, lo, (size_t)n + 1);
      return 1;
    }
    return -1;
  }
  struct addrinfo hints, *found = NULL;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = family == 4 ? AF_INET : family == 6 ? AF_INET6 : AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  int error = getaddrinfo(host, NULL, &hints, &found);
  if (error) return error == EAI_AGAIN ? -2 : -1;
  int64_t count = 0, at = 0;
  out[0] = 0;
  for (struct addrinfo *a = found; a; a = a->ai_next) {
    if (a->ai_family != AF_INET && a->ai_family != AF_INET6) continue;
    char text[INET6_ADDRSTRLEN] = "";
    int v6 = a->ai_family == AF_INET6;
    inet_ntop(a->ai_family, v6 ? (void *)&((struct sockaddr_in6 *)a->ai_addr)->sin6_addr : (void *)&((struct sockaddr_in *)a->ai_addr)->sin_addr, text, sizeof text);
    int64_t n = (int64_t)strlen(text);
    if (at + n + 2 > size) break;
    if (count) out[at++] = '\n';
    memcpy(out + at, text, n + 1);
    at += n;
    count++;
  }
  freeaddrinfo(found);
  return count ? count : -1;
}
