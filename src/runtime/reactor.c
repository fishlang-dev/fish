// process.kill: 0, or the errno that refused it.
int64_t fsh_rt_kill(int64_t pid, int64_t sig) {
  return kill((pid_t)pid, (int)sig) == 0 ? 0 : errno;
}

// The reactor: a thread waiting on kqueue (macOS), epoll (Linux) or an I/O completion port
// (Windows) for the sockets tasks wait on. Each interest is one task waiting for one socket to be
// readable or writable, once, holding a count on the task, so shutdown can give back those never
// woken. A socket's interests are found by its descriptor in a table of pages made as they are
// needed, and guarded by one of a set of locks picked by descriptor, so a wait or a ready event
// touches only its own socket's and contends only with sockets sharing its lock. The directory of
// pages grows to reach any descriptor; one it outgrew is kept, since a reader may still hold it.
typedef void (*fsh_io_cb)(void *ctx, int32_t readable, int32_t writable, int32_t closing);
typedef struct { int32_t writing; fsh_task *task; fsh_io_cb cb; void *ctx; } fsh_interest;
typedef struct { fsh_interest *items; int32_t count, capacity; } fsh_interests;
#define FSH_IO_PAGE 1024
#define FSH_IO_LOCKS 64
typedef struct { int64_t size; fsh_interests *pages[]; } fsh_io_directory;
static fsh_io_directory *fsh_io_pages = NULL;
static pthread_mutex_t fsh_io_growing = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t fsh_io_locks[FSH_IO_LOCKS] = { [0 ... FSH_IO_LOCKS - 1] = PTHREAD_MUTEX_INITIALIZER };
static int fsh_poller = -1;
static int32_t fsh_io_stopping = 0;
static pthread_t fsh_io_thread;
#if !defined(__APPLE__) && !defined(_WIN32)
static int fsh_io_wake = -1;
#endif

#ifdef _WIN32
// Windows tells readiness through AFD, the driver beneath Winsock, as wepoll and mio ask it: a
// poll of one socket for one direction is an I/O request on a handle to AFD that the completion
// port completes once the socket is ready, so it is one-shot as kqueue's and epoll's interests are.
#define FSH_AFD_RECEIVE 0x0001
#define FSH_AFD_SEND 0x0004
#define FSH_AFD_DISCONNECT 0x0008
#define FSH_AFD_ABORT 0x0010
#define FSH_AFD_LOCAL_CLOSE 0x0020
#define FSH_AFD_ACCEPT 0x0080
#define FSH_AFD_CONNECT_FAIL 0x0100
#define FSH_AFD_FAILED (FSH_AFD_DISCONNECT | FSH_AFD_ABORT | FSH_AFD_LOCAL_CLOSE | FSH_AFD_CONNECT_FAIL)
typedef struct { HANDLE handle; ULONG events; NTSTATUS status; } fsh_afd_handle;
typedef struct { LARGE_INTEGER timeout; ULONG count; ULONG exclusive; fsh_afd_handle handles[1]; } fsh_afd_poll;
typedef struct { IO_STATUS_BLOCK io; fsh_afd_poll poll; int fd; int32_t writing; } fsh_afd_op;
static HANDLE fsh_iocp = NULL;
static HANDLE fsh_afd = NULL;

static void fsh_afd_open(void) {
  fsh_iocp = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 1);
  static WCHAR name[] = L"\\Device\\Afd\\Fish";
  UNICODE_STRING path = { sizeof name - sizeof(WCHAR), sizeof name, name };
  OBJECT_ATTRIBUTES attributes;
  InitializeObjectAttributes(&attributes, &path, 0, NULL, NULL);
  IO_STATUS_BLOCK io;
  if (NtCreateFile(&fsh_afd, SYNCHRONIZE, &attributes, &io, NULL, 0, FILE_SHARE_READ | FILE_SHARE_WRITE, FILE_OPEN, 0, NULL, 0) != 0) {
    fputs("fish: can't open AFD to wait on sockets\n", stderr);
    fsh_abandoned = 1;
    exit(101);
  }
  CreateIoCompletionPort(fsh_afd, fsh_iocp, 0, 0);
  SetFileCompletionNotificationModes(fsh_afd, FILE_SKIP_SET_EVENT_ON_HANDLE);
}
#endif

static pthread_mutex_t *fsh_io_lock_of(int fd) {
  return &fsh_io_locks[(unsigned)fd % FSH_IO_LOCKS];
}

// A descriptor's interests, under its lock; with make, its page is made if it isn't yet. Pages
// are made and the directory grown under fsh_io_growing, and a descriptor's page is made under
// its lock, so a reader holding that lock finds it in whichever directory it loads.
static fsh_interests *fsh_io_interests(int fd, int32_t make) {
  if (fd < 0) return NULL;
  int64_t index = fd / FSH_IO_PAGE;
  fsh_io_directory *dir = __atomic_load_n(&fsh_io_pages, __ATOMIC_ACQUIRE);
  fsh_interests *page = dir && index < dir->size ? __atomic_load_n(&dir->pages[index], __ATOMIC_ACQUIRE) : NULL;
  if (!page && make) {
    pthread_mutex_lock(&fsh_io_growing);
    dir = fsh_io_pages;
    if (!dir || index >= dir->size) {
      int64_t size = dir ? dir->size : 64;
      while (size <= index) size *= 2;
      fsh_io_directory *grown = fsh_xcalloc(1, sizeof(fsh_io_directory) + (size_t)size * sizeof(fsh_interests *));
      grown->size = size;
      if (dir) memcpy(grown->pages, dir->pages, (size_t)dir->size * sizeof(fsh_interests *));
      __atomic_store_n(&fsh_io_pages, grown, __ATOMIC_RELEASE);
      dir = grown;
    }
    page = dir->pages[index];
    if (!page) {
      page = fsh_xcalloc(FSH_IO_PAGE, sizeof(fsh_interests));
      __atomic_store_n(&dir->pages[index], page, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&fsh_io_growing);
  }
  return page ? &page[fd % FSH_IO_PAGE] : NULL;
}

// Arms the kernel for what is still wanted of a socket: on epoll one registration covers both
// directions, so it is set again from the socket's whole list.
static void fsh_io_arm(int fd, int32_t writing) {
#ifdef __APPLE__
  struct kevent change;
  EV_SET(&change, fd, writing ? EVFILT_WRITE : EVFILT_READ, EV_ADD | EV_ONESHOT, 0, 0, NULL);
  kevent(fsh_poller, &change, 1, NULL, 0, NULL);
#elif defined(_WIN32)
  // The poll goes to the base socket, beneath any layered service provider.
  SOCKET base = (SOCKET)fd;
  DWORD bytes = 0;
  WSAIoctl((SOCKET)fd, SIO_BASE_HANDLE, NULL, 0, &base, sizeof base, &bytes, NULL, NULL);
  fsh_afd_op *op = fsh_xcalloc(1, sizeof *op);
  op->fd = fd;
  op->writing = writing;
  op->poll.timeout.QuadPart = INT64_MAX;
  op->poll.count = 1;
  op->poll.handles[0].handle = (HANDLE)base;
  op->poll.handles[0].events = FSH_AFD_FAILED | (writing ? FSH_AFD_SEND : FSH_AFD_RECEIVE | FSH_AFD_ACCEPT);
  op->io.Status = STATUS_PENDING;
  NTSTATUS status = NtDeviceIoControlFile(fsh_afd, NULL, NULL, op, &op->io, 0x00012024, &op->poll, sizeof op->poll, &op->poll, sizeof op->poll);
  // A request that fails at once never reaches the port: its waiters are woken to find out why.
  if (status != 0 && status != STATUS_PENDING) {
    free(op);
    PostQueuedCompletionStatus(fsh_iocp, 0, (ULONG_PTR)fd + 2, NULL);
  }
#else
  (void)writing;
  uint32_t events = EPOLLONESHOT;
  fsh_interests *in = fsh_io_interests(fd, 0);
  for (int32_t i = 0; in && i < in->count; i++) events |= in->items[i].writing ? EPOLLOUT : EPOLLIN;
  struct epoll_event event = { .events = events, .data.fd = fd };
  if (epoll_ctl(fsh_poller, EPOLL_CTL_MOD, fd, &event) < 0) epoll_ctl(fsh_poller, EPOLL_CTL_ADD, fd, &event);
#endif
}

// A task waits for a socket to be ready. Several may wait on one socket, as tasks sharing a
// cloned listener do, and each is woken.
static void fsh_io_wait(int fd, int32_t writing, fsh_task *task) {
  // Once the runtime has stopped nothing wakes a waiter, whose task is dropped where it waits.
  if (fsh_ended) return;
  pthread_mutex_t *lock = fsh_io_lock_of(fd);
  pthread_mutex_lock(lock);
  fsh_interests *in = fsh_io_interests(fd, 1);
  int32_t at = 0;
  while (at < in->count && (in->items[at].writing != writing || in->items[at].task != task)) at++;
  if (at == in->count) {
    if (in->count == in->capacity) {
      in->capacity = in->capacity ? in->capacity * 2 : 2;
      in->items = fsh_xrealloc(in->items, (size_t)in->capacity * sizeof(fsh_interest));
    }
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    in->items[in->count++] = (fsh_interest){ writing, task, NULL, NULL };
    fsh_tl_io(task, fd, writing, 1, 0);
  }
#ifdef __APPLE__
  // A kqueue filter is armed for the socket alone, whoever else waits on it, so the system call
  // is made outside the lock. Arming one already taken, or a descriptor closed and reused since,
  // at worst wakes a waiter early, which finds nothing to read and waits again.
  pthread_mutex_unlock(lock);
  fsh_io_arm(fd, writing);
#else
  fsh_io_arm(fd, writing);
  pthread_mutex_unlock(lock);
#endif
}

// Registers a one-shot readiness callback on fd for the given direction. Returns 1 if newly added
// (the callback will be invoked once when ready, on forget, or on reactor shutdown), or 0 if
// already registered or if the reactor is not running.
__attribute__((unused)) static int32_t fsh_io_wait_cb(int fd, int32_t writing, fsh_io_cb cb, void *ctx) {
  if (fsh_ended || fsh_poller < 0 || fd < 0 || !cb) return 0;
  pthread_mutex_t *lock = fsh_io_lock_of(fd);
  pthread_mutex_lock(lock);
  fsh_interests *in = fsh_io_interests(fd, 1);
  int32_t at = 0;
  while (at < in->count && (in->items[at].writing != writing || in->items[at].cb != cb || in->items[at].ctx != ctx)) at++;
  int32_t added = 0;
  if (at == in->count) {
    if (in->count == in->capacity) {
      in->capacity = in->capacity ? in->capacity * 2 : 2;
      in->items = fsh_xrealloc(in->items, (size_t)in->capacity * sizeof(fsh_interest));
    }
    in->items[in->count++] = (fsh_interest){ writing, NULL, cb, ctx };
    added = 1;
  }
#ifdef __APPLE__
  pthread_mutex_unlock(lock);
  fsh_io_arm(fd, writing);
#else
  fsh_io_arm(fd, writing);
  pthread_mutex_unlock(lock);
#endif
  return added;
}

// Takes out the interests in a socket that are ready, or all of them when it is closing, and
// wakes their tasks outside the lock. On epoll, what is still wanted of it is armed again.
static void fsh_io_take(int fd, int32_t readable, int32_t writable, int32_t closing) {
  pthread_mutex_t *lock = fsh_io_lock_of(fd);
  pthread_mutex_lock(lock);
  fsh_interests *in = fsh_io_interests(fd, 0);
  fsh_interest *woken = NULL;
  int64_t count = 0;
  for (int32_t i = 0; in && i < in->count;) {
    fsh_interest *it = &in->items[i];
    if (!(closing || (it->writing ? writable : readable))) { i++; continue; }
    woken = fsh_xrealloc(woken, (size_t)(count + 1) * sizeof *woken);
    woken[count++] = *it;
    if (it->task) fsh_tl_io(it->task, fd, it->writing, 0, closing);
    in->items[i] = in->items[--in->count];
  }
#if !defined(__APPLE__) && !defined(_WIN32)
  if (!closing && in && in->count > 0) fsh_io_arm(fd, in->items[0].writing);
#endif
  pthread_mutex_unlock(lock);
  for (int64_t i = 0; i < count; i++) {
    if (woken[i].task) fsh_wake_waiter(woken[i].task);
    else if (woken[i].cb) woken[i].cb(woken[i].ctx, readable, writable, closing);
  }
  free(woken);
}

// A socket is closing: those waiting on it are woken, to find it gone.
static void fsh_io_forget(int fd) { fsh_io_take(fd, 0, 0, 1); }

// Wakes the tasks waiting on what the kernel says is ready.
static void fsh_io_ready(int fd, int32_t readable, int32_t writable) { fsh_io_take(fd, readable, writable, 0); }

static void *fsh_io_loop(void *arg) {
  FSH_TL_ROLE("reactor");
  for (;;) {
#ifdef __APPLE__
    struct kevent events[64];
    int n = kevent(fsh_poller, NULL, 0, events, 64, NULL);
    for (int i = 0; i < n; i++) {
      if (events[i].filter == EVFILT_USER) continue;
      int fd = (int)events[i].ident;
      int32_t error = (events[i].flags & (EV_EOF | EV_ERROR)) != 0;
      fsh_io_ready(fd, events[i].filter == EVFILT_READ || error, events[i].filter == EVFILT_WRITE || error);
    }
#elif defined(_WIN32)
    OVERLAPPED_ENTRY events[64];
    ULONG n = 0;
    if (!GetQueuedCompletionStatusEx(fsh_iocp, events, 64, &n, INFINITE, FALSE)) n = 0;
    for (ULONG i = 0; i < n; i++) {
      fsh_afd_op *op = (fsh_afd_op *)events[i].lpOverlapped;
      // A key past 1 is a poll that failed as it was asked, for the socket it names.
      if (!op) {
        if (events[i].lpCompletionKey > 1) fsh_io_ready((int)(events[i].lpCompletionKey - 2), 1, 1);
        continue;
      }
      int32_t error = op->io.Status != 0 || (op->poll.handles[0].events & FSH_AFD_FAILED) != 0;
      fsh_io_ready(op->fd, !op->writing || error, op->writing || error);
      free(op);
    }
#else
    struct epoll_event events[64];
    int n = epoll_wait(fsh_poller, events, 64, -1);
    for (int i = 0; i < n; i++) {
      if (events[i].data.fd == fsh_io_wake) continue;
      int32_t error = (events[i].events & (EPOLLERR | EPOLLHUP)) != 0;
      fsh_io_ready(events[i].data.fd, (events[i].events & EPOLLIN) || error, (events[i].events & EPOLLOUT) || error);
    }
#endif
    if (__atomic_load_n(&fsh_io_stopping, __ATOMIC_ACQUIRE)) return arg;
  }
}

static void fsh_io_start(void) {
#ifdef __APPLE__
  fsh_poller = kqueue();
  if (fsh_poller >= 0) fcntl(fsh_poller, F_SETFD, FD_CLOEXEC);
  struct kevent wake;
  EV_SET(&wake, 0, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
  kevent(fsh_poller, &wake, 1, NULL, 0, NULL);
#elif defined(_WIN32)
  fsh_afd_open();
#else
  fsh_poller = epoll_create1(EPOLL_CLOEXEC);
  fsh_io_wake = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
  struct epoll_event event = { .events = EPOLLIN, .data.fd = fsh_io_wake };
  epoll_ctl(fsh_poller, EPOLL_CTL_ADD, fsh_io_wake, &event);
#endif
  pthread_create(&fsh_io_thread, NULL, fsh_io_loop, NULL);
}

// Stops the reactor and gives back the counts its interests hold on tasks never woken.
static void fsh_io_stop(void) {
  __atomic_store_n(&fsh_io_stopping, 1, __ATOMIC_RELEASE);
#ifdef __APPLE__
  struct kevent wake;
  EV_SET(&wake, 0, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
  kevent(fsh_poller, &wake, 1, NULL, 0, NULL);
#elif defined(_WIN32)
  PostQueuedCompletionStatus(fsh_iocp, 0, 1, NULL);
#else
  uint64_t one = 1;
  (void)!write(fsh_io_wake, &one, sizeof one);
#endif
  pthread_join(fsh_io_thread, NULL);
  // Each list is taken out under its lock first: a release may drop a socket, which looks
  // through its list.
  fsh_io_directory *dir = __atomic_load_n(&fsh_io_pages, __ATOMIC_ACQUIRE);
  for (int64_t page = 0; dir && page < dir->size; page++) {
    if (!dir->pages[page]) continue;
    for (int64_t at = page * FSH_IO_PAGE; at < (page + 1) * FSH_IO_PAGE; at++) {
      pthread_mutex_t *lock = fsh_io_lock_of((int)at);
      pthread_mutex_lock(lock);
      fsh_interests *in = fsh_io_interests((int)at, 0);
      fsh_interests left = *in;
      *in = (fsh_interests){ NULL, 0, 0 };
      pthread_mutex_unlock(lock);
      for (int32_t i = 0; i < left.count; i++) {
        if (left.items[i].task) fsh_task_release(left.items[i].task);
        else if (left.items[i].cb) left.items[i].cb(left.items[i].ctx, 0, 0, 1);
      }
      free(left.items);
    }
  }
#ifdef _WIN32
  // Polls still pending complete into the port as it closes, and their memory goes with the process.
  CloseHandle(fsh_afd);
  CloseHandle(fsh_iocp);
#else
  close(fsh_poller);
  fsh_poller = -1;
#ifndef __APPLE__
  close(fsh_io_wake);
#endif
#endif
}

struct fsh_file_job;
void fsh_rt_file_job_release(struct fsh_file_job *job);

// A socket's block: its count and its file descriptor, closed with the last count. A connect
// waiting on a host name's lookup has no descriptor yet, only the lookup's job; once looked up,
// it keeps the job while connecting to its tried-th address, to fall back to the next, and the
// time after which that attempt gives way to the next address, or 0. A TLS stream, or a listener
// whose connections are, also has its TLS state and the TLS runtime's calls for it, which only
// that runtime sets, so a program without TLS links no TLS library.
struct fsh_tls_ops;
struct fsh_sim_sock;
static void fsh_sim_sock_close(struct fsh_sim_sock *s);
// Per-(task, waiter, direction) read/write timeout deadline on a socket, so concurrent reads or
// writes on the same socket (across tasks or within one task) each keep their own deadline and
// cancelling one leaves the others intact.
typedef struct fsh_sock_deadline {
  fsh_task *task;
  const void *waiter;
  int32_t writing;
  int64_t deadline;
  struct fsh_sock_deadline *next;
} fsh_sock_deadline;

#define FSH_DEADLINE_LOCKS 64
static pthread_mutex_t fsh_deadline_locks[FSH_DEADLINE_LOCKS] = { [0 ... FSH_DEADLINE_LOCKS - 1] = PTHREAD_MUTEX_INITIALIZER };

static pthread_mutex_t *fsh_deadline_lock_of(const void *s) {
  return &fsh_deadline_locks[((uintptr_t)s >> 4) % FSH_DEADLINE_LOCKS];
}

// A stream's read and write timeouts are in nanoseconds, 0 for none, and deadlines holds one entry
// per waiting (task, direction).
typedef struct { int64_t count; int fd; int32_t tried; int64_t deadline; struct fsh_file_job *lookup; void *tls; const struct fsh_tls_ops *tls_ops; struct fsh_sim_sock *sim; int64_t read_timeout, write_timeout; fsh_sock_deadline *deadlines; } fsh_socket;
typedef struct fsh_tls_ops {
  int32_t (*read)(fsh_socket *s, int64_t max, fsh_task *task, fsh_array *out, fsh_str **message);
  int32_t (*write)(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, fsh_str **message);
  // Gives a listener's new connection its TLS state, or 0 when it can't.
  int (*accepted)(fsh_socket *listener, fsh_socket *conn);
  void (*release)(fsh_socket *s);
  // Sends close_notify ahead of the write half's FIN, when it can without waiting.
  void (*shutdown)(fsh_socket *s);
  // Non-blocking check that an idle TLS stream is still open with no buffered or incoming data.
  int (*quiet)(fsh_socket *s);
} fsh_tls_ops;

// Linux marks a new socket close-on-exec as it makes it, so a child spawned on another thread
// meanwhile can't inherit it; macOS can't, and its spawns close what they don't name instead.
#ifdef __APPLE__
#define FSH_SOCK_CLOEXEC 0
#define FSH_ACCEPT(fd, from, size) accept(fd, from, size)
#else
#define FSH_SOCK_CLOEXEC SOCK_CLOEXEC
#define FSH_ACCEPT(fd, from, size) accept4(fd, from, size, SOCK_CLOEXEC)
#endif

static fsh_socket *fsh_socket_new(int fd) {
  fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
  // A program the Fish program starts doesn't inherit its sockets.
  fcntl(fd, F_SETFD, FD_CLOEXEC);
#ifdef __APPLE__
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
  fsh_socket *s = fsh_rt_alloc(sizeof(fsh_socket));
  s->count = 1;
  s->fd = fd;
  s->tried = 0;
  s->deadline = 0;
  s->lookup = NULL;
  s->tls = NULL;
  s->tls_ops = NULL;
  s->sim = NULL;
  s->read_timeout = s->write_timeout = 0;
  s->deadlines = NULL;
  return s;
}

// A TCP connection sends each write at once unless 'setNoDelay(false)' says not to, as Go's do: held
// back until the last one is acknowledged, a second small write waits out the peer's delayed
// acknowledgement, 40 ms on Linux. A system that refuses the option leaves the socket working without.
static void fsh_tcp_prompt(int fd) {
  int on = 1;
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (const void *)&on, sizeof on);
}

void fsh_rt_socket_release(fsh_socket *s) {
  if (!s || __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  for (fsh_sock_deadline *d = s->deadlines; d;) {
    fsh_sock_deadline *next = d->next;
    fsh_timer_cancel(d->task, d, NULL);
    fsh_rt_free(d);
    d = next;
  }
  s->deadlines = NULL;
  if (s->tls) s->tls_ops->release(s);
  if (s->sim) fsh_sim_sock_close(s->sim);
  if (s->fd >= 0) {
    if (fsh_poller >= 0) fsh_io_forget(s->fd);
    close(s->fd);
  }
  fsh_rt_file_job_release(s->lookup);
  fsh_rt_free(s);
}

// Takes off a connect attempt's deadline timer, fired or not, so it neither holds nor wakes the task.
static void fsh_connect_untimed(fsh_socket *s, fsh_task *task) {
  if (!s->deadline) return;
  FSH_ASSUME(task->refs > 1); // the task connecting holds a reference besides its timer's
  fsh_timer_cancel(task, s, NULL);
  s->deadline = 0;
}

// A failed call's IoError message: what was being done, and the system's reason.
// An errno's code, as ENOENT, and libuv's wording for it, which errors carry.
static const struct { int number; const char *code, *text; } fsh_errnos[] = {
  {ENOENT, "ENOENT", "no such file or directory"}, {EACCES, "EACCES", "permission denied"},
  {EISDIR, "EISDIR", "illegal operation on a directory"}, {ENOTDIR, "ENOTDIR", "not a directory"},
  {EEXIST, "EEXIST", "file already exists"}, {EMFILE, "EMFILE", "too many open files"},
  {ENFILE, "ENFILE", "file table overflow"}, {ENOSPC, "ENOSPC", "no space left on device"},
  {EROFS, "EROFS", "read-only file system"}, {ELOOP, "ELOOP", "too many symbolic links encountered"},
  {ENAMETOOLONG, "ENAMETOOLONG", "name too long"}, {EPERM, "EPERM", "operation not permitted"},
  {EINVAL, "EINVAL", "invalid argument"}, {EIO, "EIO", "i/o error"}, {EBUSY, "EBUSY", "resource busy or locked"},
  {EAGAIN, "EAGAIN", "resource temporarily unavailable"}, {ENOTEMPTY, "ENOTEMPTY", "directory not empty"},
  {EXDEV, "EXDEV", "cross-device link not permitted"}, {EFBIG, "EFBIG", "file too large"},
  {ENOSYS, "ENOSYS", "function not implemented"}, {ENOTSUP, "ENOTSUP", "operation not supported on socket"},
  {EBADF, "EBADF", "bad file descriptor"}, {ECHILD, "ECHILD", "no child processes"}, {ECONNREFUSED, "ECONNREFUSED", "connection refused"},
  {ECONNRESET, "ECONNRESET", "connection reset by peer"}, {EPIPE, "EPIPE", "broken pipe"},
  {ETIMEDOUT, "ETIMEDOUT", "connection timed out"}, {EADDRINUSE, "EADDRINUSE", "address already in use"},
  {EADDRNOTAVAIL, "EADDRNOTAVAIL", "address not available"}, {ENOTCONN, "ENOTCONN", "socket is not connected"},
#ifdef ETXTBSY
  {ETXTBSY, "ETXTBSY", "text file is busy"},
#endif
  {EHOSTUNREACH, "EHOSTUNREACH", "host is unreachable"}, {ENETUNREACH, "ENETUNREACH", "network is unreachable"},
};

// The code and wording for an errno, falling back on strerror's, copied out under a lock since its
// text may be shared between threads.
static void fsh_errno_words(int error, char *code, size_t code_size, char *text, size_t text_size) {
  for (size_t i = 0; i < sizeof fsh_errnos / sizeof fsh_errnos[0]; i++) {
    if (fsh_errnos[i].number != error) continue;
    snprintf(code, code_size, "%s", fsh_errnos[i].code);
    snprintf(text, text_size, "%s", fsh_errnos[i].text);
    return;
  }
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  snprintf(code, code_size, "E%d", error);
  pthread_mutex_lock(&lock);
  snprintf(text, text_size, "%s", strerror(error));
  pthread_mutex_unlock(&lock);
}

// An IoError's parts, as the runtime gives them to the code that throws one: its message, code,
// system call and path, the last NULL when it has none.
static int32_t fsh_io_parts(fsh_str **error, const char *message, const char *code, const char *syscall, const char *path) {
  error[0] = fsh_rt_str_from_cstring(message);
  error[1] = fsh_rt_str_from_cstring(code);
  error[2] = fsh_rt_str_from_cstring(syscall);
  error[3] = path ? fsh_rt_str_from_cstring(path) : NULL;
  return 5;
}

// A socket call's failure: Fish's message with the system's reason, and its code and system
// call.
static int32_t fsh_io_failed(fsh_str **error, const char *doing, const char *syscall) {
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  int number = errno;
  char code[32], text[200], message[256];
  fsh_errno_words(number, code, sizeof code, text, sizeof text);
  pthread_mutex_lock(&lock);
  snprintf(message, sizeof message, "%s: %s", doing, strerror(number));
  pthread_mutex_unlock(&lock);
  return fsh_io_parts(error, message, code, syscall, NULL);
}

// A file call's failure, worded as "ENOENT: no such file or directory, open 'x'". A call
// on an open file, as read, names no path.
static int32_t fsh_fs_failed(fsh_str **error, int number, const char *syscall, const char *path) {
  char code[32], text[200];
  fsh_errno_words(number, code, sizeof code, text, sizeof text);
  size_t size = strlen(code) + strlen(text) + strlen(syscall) + (path ? strlen(path) : 0) + 16;
  char *message = fsh_rt_alloc(size);
  if (path) snprintf(message, size, "%s: %s, %s '%s'", code, text, syscall, path);
  else snprintf(message, size, "%s: %s, %s", code, text, syscall);
  int32_t failed = fsh_io_parts(error, message, code, syscall, path);
  fsh_rt_free(message);
  return failed;
}

// A file read or write, or a host name's lookup, on the blocking pool: threads of their own,
// apart from the executor's workers, so a slow disk or resolver never stalls other tasks. A job is counted by the future polling it and
// by the thread working on it; the thread wakes the task when done, and a future dropped first
// leaves the job to the thread to free.
typedef struct fsh_file_job {
  int64_t refs;
  int32_t op;
  int32_t done;
  int error;
  const char *syscall;
  char *path;
  fsh_array data;
  fsh_task *task;
  struct fsh_file_job *next;
#ifdef FSH_LEAK_SITES
  // The frame that submitted it, whose site what the job allocates is charged to.
  const char *site;
  const char *name;
#endif
} fsh_file_job;

static pthread_mutex_t fsh_pool_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_pool_ready = PTHREAD_COND_INITIALIZER;
static fsh_file_job *fsh_pool_head = NULL, *fsh_pool_tail = NULL;
// Threads start as jobs arrive and none is free, up to Tokio's default cap, and leave once idle
// for a while; jobs past the cap wait for a thread.
#define FSH_POOL_MAX 512
#define FSH_POOL_IDLE_SECONDS 10
// ponytail: file reads, writes and lookups queue behind blocking tasks once all 512 are busy, as in
// Tokio; give them a pool of their own if programs saturate it.
static int64_t fsh_pool_threads = 0, fsh_pool_idle = 0, fsh_pool_queued = 0;

void fsh_rt_file_job_release(fsh_file_job *job) {
  if (!job || __atomic_sub_fetch(&job->refs, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_rt_free(job->path);
  fsh_rt_free(job->data.data);
  fsh_rt_free(job);
}

// Reads a whole file: open, read until the end, close. A failure
// leaves its errno and system call.
static void fsh_read_whole(const char *path, fsh_array *data, int *error, const char **syscall) {
  if (FSH_VIRTUAL) {
    int64_t fd = fsh_sim_fs_open(path, O_RDONLY, 0);
    if (fd < 0) {
      *error = (int)(-fd);
      *syscall = "open";
      return;
    }
    int64_t room = 4096;
    data->data = fsh_rt_alloc(room);
    data->length = 0;
    for (;;) {
      if (data->length == room) {
        char *grown = fsh_rt_alloc(room * 2);
        memcpy(grown, data->data, data->length);
        fsh_rt_free(data->data);
        data->data = grown;
        room *= 2;
      }
      int64_t n = fsh_sim_fs_read(fd, (uint8_t *)data->data + data->length, room - data->length, -1);
      if (n < 0) {
        *error = (int)(-n);
        *syscall = "read";
        break;
      }
      if (n == 0) break;
      data->length += n;
    }
    data->capacity = room;
    fsh_sim_fs_fd_call(3, fd, 0);
    return;
  }
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    *error = errno;
    *syscall = "open";
    return;
  }
  int64_t room = 4096;
  data->data = fsh_rt_alloc(room);
  data->length = 0;
  for (;;) {
    if (data->length == room) {
      char *grown = fsh_rt_alloc(room * 2);
      memcpy(grown, data->data, data->length);
      fsh_rt_free(data->data);
      data->data = grown;
      room *= 2;
    }
    ssize_t n = read(fd, data->data + data->length, room - data->length);
    if (n < 0 && errno == EINTR) continue;
    if (n < 0) {
      *error = errno;
      *syscall = "read";
      break;
    }
    if (n == 0) break;
    data->length += n;
  }
  data->capacity = room;
  close(fd);
}

// Writes a whole file, creating it or emptying it first.
static void fsh_write_whole(const char *path, const fsh_array *data, int *error, const char **syscall) {
  if (FSH_VIRTUAL) {
    int64_t fd = fsh_sim_fs_open(path, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fd < 0) {
      *error = (int)(-fd);
      *syscall = "open";
      return;
    }
    for (int64_t at = 0; at < data->length;) {
      int64_t n = fsh_sim_fs_write(fd, (const uint8_t *)data->data + at, data->length - at, -1);
      if (n < 0) {
        *error = (int)(-n);
        *syscall = "write";
        break;
      }
      at += n;
    }
    int64_t cr = fsh_sim_fs_fd_call(3, fd, 0);
    if (cr < 0 && !*error) {
      *error = (int)(-cr);
      *syscall = "close";
    }
    return;
  }
  int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
  if (fd < 0) {
    *error = errno;
    *syscall = "open";
    return;
  }
  for (int64_t at = 0; at < data->length;) {
    ssize_t n = write(fd, data->data + at, data->length - at);
    if (n < 0 && errno == EINTR) continue;
    if (n < 0) {
      *error = errno;
      *syscall = "write";
      break;
    }
    at += n;
  }
  if (close(fd) < 0 && !*error) {
    *error = errno;
    *syscall = "close";
  }
}

static void fsh_file_read(fsh_file_job *job) {
  fsh_read_whole(job->path, &job->data, &job->error, &job->syscall);
}

static void fsh_file_write(fsh_file_job *job) {
  fsh_write_whole(job->path, &job->data, &job->error, &job->syscall);
}

// A host name's IPv6 and IPv4 addresses, in the order getaddrinfo gives them, into the job's data
// as sockaddr_storage, or getaddrinfo's error code.
static void fsh_host_lookup(fsh_file_job *job) {
  struct addrinfo hints, *found = NULL;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  job->error = getaddrinfo(job->path, NULL, &hints, &found);
  job->syscall = "getaddrinfo";
  if (job->error) return;
  int64_t count = 0;
  for (struct addrinfo *a = found; a; a = a->ai_next) count += a->ai_family == AF_INET || a->ai_family == AF_INET6;
  struct sockaddr_storage *at = fsh_rt_alloc(count ? count * sizeof *at : 1);
  int64_t n = 0;
  for (struct addrinfo *a = found; a; a = a->ai_next) {
    if (a->ai_family != AF_INET && a->ai_family != AF_INET6) continue;
    memset(&at[n], 0, sizeof at[n]);
    memcpy(&at[n++], a->ai_addr, a->ai_addrlen);
  }
  freeaddrinfo(found);
  job->data.data = (char *)at;
  job->data.length = job->data.capacity = count * sizeof *at;
  if (!count) job->error = EAI_NONAME;
}

// readFileSync, writeFileSync and existsSync: the same reads and writes, on the calling thread.
// Each gives 1, or 5 with the IoError's parts, as a file future's poll does.
int32_t fsh_rt_fs_read_sync(fsh_str *path, fsh_array *out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "open", "");
  fsh_array data = { 0 };
  int failure = 0;
  const char *syscall = NULL;
  fsh_read_whole(c, &data, &failure, &syscall);
  int32_t result = 1;
  if (failure) {
    fsh_rt_free(data.data);
    result = fsh_fs_failed(error, failure, syscall, strcmp(syscall, "open") == 0 ? c : NULL);
  } else *out = data;
  fsh_rt_free(c);
  return result;
}

int32_t fsh_rt_fs_write_sync(fsh_str *path, const fsh_array *bytes, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "open", "");
  int failure = 0;
  const char *syscall = NULL;
  fsh_write_whole(c, bytes, &failure, &syscall);
  int32_t result = failure ? fsh_fs_failed(error, failure, syscall, strcmp(syscall, "open") == 0 ? c : NULL) : 1;
  fsh_rt_free(c);
  return result;
}

int32_t fsh_rt_fs_exists(fsh_str *path) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return 0;
  int found = FSH_VIRTUAL ? (fsh_sim_fs_access_c(c, F_OK) == 0) : (access(c, F_OK) == 0);
  fsh_rt_free(c);
  return found;
}

// statSync and lstatSync: size, mode, kind (1 a file, 2 a directory, 3 a symbolic link, 0
// anything else) and the modification time in milliseconds, as Stats has them.
int32_t fsh_rt_fs_stat(fsh_str *path, int32_t follow, int64_t *out, double *mtime, fsh_str **error) {
  const char *syscall = follow ? "stat" : "lstat";
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, syscall, "");
  if (FSH_VIRTUAL) {
    int64_t full[8];
    double times[4];
    int64_t r = fsh_sim_fs_path_stat(c, follow, full, times);
    if (r < 0) {
      int32_t failed = fsh_fs_failed(error, (int)(-r), syscall, c);
      fsh_rt_free(c);
      return failed;
    }
    fsh_rt_free(c);
    out[0] = full[0];
    out[1] = full[1];
    out[2] = full[2];
    *mtime = times[0];
    return 1;
  }
  struct stat st;
  if ((follow ? stat(c, &st) : lstat(c, &st)) != 0) {
    int32_t failed = fsh_fs_failed(error, errno, syscall, c);
    fsh_rt_free(c);
    return failed;
  }
  fsh_rt_free(c);
  out[0] = st.st_size;
  out[1] = st.st_mode;
  out[2] = S_ISREG(st.st_mode) ? 1 : S_ISDIR(st.st_mode) ? 2 : S_ISLNK(st.st_mode) ? 3 : 0;
#ifdef __APPLE__
  struct timespec m = st.st_mtimespec;
#else
  struct timespec m = st.st_mtim;
#endif
  *mtime = (double)m.tv_sec * 1000 + (double)m.tv_nsec / 1e6;
  return 1;
}

static int fsh_by_name(const void *a, const void *b) {
  return strcmp(*(const char *const *)a, *(const char *const *)b);
}

// readdirSync: the names in a directory, without . and .., sorted by byte order.
int32_t fsh_rt_fs_readdir(fsh_str *path, fsh_array *out, fsh_str **error) {
  out->data = NULL;
  out->length = out->capacity = 0;
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "scandir", "");
  if (FSH_VIRTUAL) {
    fsh_sim_fs_ensure();
    if (fsh_sim_fs_should_io_error()) {
      int32_t failed = fsh_fs_failed(error, EIO, "scandir", c);
      fsh_rt_free(c);
      return failed;
    }
    fsh_sim_inode *node = NULL;
    int r = fsh_sim_fs_resolve(c, 1, 0, &node, NULL, NULL, NULL);
    if (r < 0 || node->kind != FSH_SIM_INODE_DIR) {
      int32_t failed = fsh_fs_failed(error, r < 0 ? -r : ENOTDIR, "scandir", c);
      fsh_rt_free(c);
      return failed;
    }
    fsh_rt_free(c);
    int64_t count = node->entry_count;
    if (count > 0) {
      char **names = fsh_rt_alloc(count * sizeof(char *));
      for (int64_t i = 0; i < count; i++) names[i] = node->entries[i].name;
      qsort(names, (size_t)count, sizeof(char *), fsh_by_name);
      for (int64_t i = 0; i < count; i++) fsh_add(out, fsh_rt_str_from_cstring(names[i]));
      fsh_rt_free(names);
    }
    return 1;
  }
  DIR *dir = opendir(c);
  if (!dir) {
    int32_t failed = fsh_fs_failed(error, errno, "scandir", c);
    fsh_rt_free(c);
    return failed;
  }
  fsh_rt_free(c);
  int64_t count = 0, room = 16;
  char **names = fsh_rt_alloc(room * sizeof(char *));
  for (struct dirent *entry; (entry = readdir(dir));) {
    if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;
    if (count == room) {
      char **grown = fsh_rt_alloc(room * 2 * sizeof(char *));
      memcpy(grown, names, count * sizeof(char *));
      fsh_rt_free(names);
      names = grown;
      room *= 2;
    }
    size_t n = strlen(entry->d_name);
    names[count] = fsh_rt_alloc(n + 1);
    memcpy(names[count++], entry->d_name, n + 1);
  }
  closedir(dir);
  qsort(names, count, sizeof(char *), fsh_by_name);
  for (int64_t i = 0; i < count; i++) {
    fsh_add(out, fsh_rt_str_from_cstring(names[i]));
    fsh_rt_free(names[i]);
  }
  fsh_rt_free(names);
  return 1;
}

// realpathSync: the resolved path. The path is first made absolute and
// normalised, so ".." takes back the part before it whether that is a link or not, and an empty
// path is the working directory. A failure names the part the walk stops at, followed a part at a
// time: a missing part fails its lstat, and a link that can't be followed its stat, each named
// with the links before it resolved.
int32_t fsh_rt_fs_realpath(fsh_str *path, fsh_str **out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "lstat", "");
  if (FSH_VIRTUAL) {
    char *resolved = NULL;
    int r = fsh_sim_fs_realpath_c(c, &resolved);
    if (r < 0) {
      int32_t failed = fsh_fs_failed(error, -r, "lstat", c);
      fsh_rt_free(c);
      return failed;
    }
    fsh_rt_free(c);
    *out = fsh_rt_str_from_cstring(resolved);
    free(resolved);
    return 1;
  }
  char cwd[PATH_MAX];
  if (c[0] != '/' && !getcwd(cwd, sizeof cwd)) {
    int failure = errno;
    fsh_rt_free(c);
    return fsh_fs_failed(error, failure, "uv_cwd", NULL);
  }
  size_t size = (c[0] == '/' ? 0 : strlen(cwd)) + strlen(c) + 2;
  char *whole = fsh_rt_alloc(size);
  snprintf(whole, size, "%s/%s", c[0] == '/' ? "" : cwd, c);
  fsh_rt_free(c);
  char *parts = fsh_rt_alloc(size + 1);
  size_t n = 0;
  char *rest = NULL;
  for (char *part = strtok_r(whole, "/", &rest); part; part = strtok_r(NULL, "/", &rest)) {
    if (strcmp(part, ".") == 0) continue;
    if (strcmp(part, "..") == 0) {
      while (n > 0 && parts[n - 1] != '/') n--;
      if (n > 0) n--;
      continue;
    }
    parts[n++] = '/';
    size_t k = strlen(part);
    memcpy(parts + n, part, k);
    n += k;
  }
  if (n == 0) parts[n++] = '/';
  parts[n] = 0;
  fsh_rt_free(whole);
  char *resolved = realpath(parts, NULL);
  if (resolved) {
    fsh_rt_free(parts);
    *out = fsh_rt_str_from_cstring(resolved);
    free(resolved);
    return 1;
  }
  int failure = errno;
  char *done = fsh_rt_alloc(size + PATH_MAX + 2);
  done[0] = 0;
  const char *call = "lstat";
  struct stat st;
  rest = NULL;
  for (char *part = strtok_r(parts, "/", &rest); part; part = strtok_r(NULL, "/", &rest)) {
    size_t k = strlen(done);
    snprintf(done + k, size + PATH_MAX + 2 - k, "/%s", part);
    if (lstat(done, &st) != 0) {
      failure = errno;
      break;
    }
    if (!S_ISLNK(st.st_mode)) continue;
    char *real = stat(done, &st) == 0 ? realpath(done, NULL) : NULL;
    if (!real) {
      failure = errno;
      call = "stat";
      break;
    }
    snprintf(done, size + PATH_MAX + 2, "%s", strcmp(real, "/") == 0 ? "" : real);
    free(real);
  }
  int32_t result = fsh_fs_failed(error, failure, call, done[0] ? done : "/");
  fsh_rt_free(done);
  fsh_rt_free(parts);
  return result;
}

