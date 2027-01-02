
#ifdef __linux__
// For sched_getaffinity's CPU sets.
#define _GNU_SOURCE
#endif
#include <math.h>
#include <stdio.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#ifndef __wasi__
#include <unwind.h>
#endif
#include <pthread.h>
#include <sched.h>
#include <time.h>
#include <errno.h>
#include <limits.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <dirent.h>
#include <signal.h>
#ifndef __wasi__
#include <setjmp.h>
#endif

static void *fsh_xmalloc(size_t size) {
  void *p = malloc(size ? size : 1);
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return p;
}

static void *fsh_xcalloc(size_t count, size_t size) {
  void *p = calloc(count ? count : 1, size ? size : 1);
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return p;
}

static void *fsh_xrealloc(void *ptr, size_t size) {
  void *p = realloc(ptr, size ? size : 1);
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return p;
}
#ifdef _WIN32
// Windows, through MinGW-w64 and UCRT: the POSIX calls the runtime makes, given over Winsock and
// Win32. A socket is a Winsock handle the runtime holds as an int, as every handle fits in 32
// bits; the sockets made here are remembered, so close, read, write and fcntl know a socket from
// a C runtime descriptor. What Windows has no form of (child processes, signals beyond Ctrl-C,
// users, file watching) fails with ENOSYS where it is called.
#include <winsock2.h>
#include <ws2tcpip.h>
#include <afunix.h>
#include <windows.h>
#include <winternl.h>
#include <mswsock.h>
#include <io.h>
#include <direct.h>
#include <process.h>
#include <unistd.h>
#include <sys/utime.h>

typedef int uid_t_fsh;
#define uid_t uid_t_fsh
typedef int gid_t;
typedef unsigned long sigset_t;
typedef unsigned long nfds_t_fsh;
#define nfds_t nfds_t_fsh

__attribute__((constructor)) static void fsh_win_start(void) {
  WSADATA data;
  WSAStartup(MAKEWORD(2, 2), &data);
  // Bytes are written as they are, as on every other platform: no CRLF in place of a newline.
  _setmode(0, _O_BINARY);
  _setmode(1, _O_BINARY);
  _setmode(2, _O_BINARY);
  _set_fmode(_O_BINARY);
}

// The IR prints to stderr with dprintf, which UCRT doesn't have.
int dprintf(int fd, const char *format, ...) {
  va_list args, again;
  va_start(args, format);
  va_copy(again, args);
  char small[512];
  int n = vsnprintf(small, sizeof small, format, args);
  va_end(args);
  char *text = small;
  if (n >= (int)sizeof small) {
    text = fsh_xmalloc((size_t)n + 1);
    vsnprintf(text, (size_t)n + 1, format, again);
  }
  va_end(again);
  if (n > 0) _write(fd, text, (unsigned)n);
  if (text != small) free(text);
  return n;
}

// The sockets live now, by handle. ponytail: one table under one lock, scanned linearly on a
// collision; a hash set sized to the open sockets if thousands are open at once.
#define FSH_WIN_SOCKETS 65536
static int fsh_win_socket_table[FSH_WIN_SOCKETS];
static SRWLOCK fsh_win_socket_lock = SRWLOCK_INIT;
static int fsh_win_socket_slot(int fd, int adding) {
  unsigned h = ((unsigned)fd >> 2) % FSH_WIN_SOCKETS;
  for (int i = 0; i < FSH_WIN_SOCKETS; i++, h = (h + 1) % FSH_WIN_SOCKETS) {
    if (fsh_win_socket_table[h] == fd + 1) return (int)h;
    if (fsh_win_socket_table[h] == 0) return adding ? (int)h : -1;
  }
  return -1;
}
static void fsh_win_socket_add(int fd) {
  AcquireSRWLockExclusive(&fsh_win_socket_lock);
  int at = fsh_win_socket_slot(fd, 1);
  if (at >= 0) fsh_win_socket_table[at] = fd + 1;
  ReleaseSRWLockExclusive(&fsh_win_socket_lock);
}
// A slot emptied is marked -1, so the probes that passed it go on.
static void fsh_win_socket_remove(int fd) {
  AcquireSRWLockExclusive(&fsh_win_socket_lock);
  int at = fsh_win_socket_slot(fd, 0);
  if (at >= 0) fsh_win_socket_table[at] = -1;
  ReleaseSRWLockExclusive(&fsh_win_socket_lock);
}
static int fsh_win_is_socket(int fd) {
  AcquireSRWLockShared(&fsh_win_socket_lock);
  int at = fsh_win_socket_slot(fd, 0);
  ReleaseSRWLockShared(&fsh_win_socket_lock);
  return at >= 0;
}

// Winsock's errors as the errno values the runtime reads.
static int fsh_win_errno(int e) {
  switch (e) {
  case WSAEWOULDBLOCK: return EAGAIN;
  case WSAEINPROGRESS: return EINPROGRESS;
  case WSAEALREADY: return EALREADY;
  case WSAEINTR: return EINTR;
  case WSAEBADF: case WSAENOTSOCK: return EBADF;
  case WSAEACCES: return EACCES;
  case WSAEFAULT: return EFAULT;
  case WSAEINVAL: return EINVAL;
  case WSAEMFILE: return EMFILE;
  case WSAEMSGSIZE: return EMSGSIZE;
  case WSAEAFNOSUPPORT: return EAFNOSUPPORT;
  case WSAEADDRINUSE: return EADDRINUSE;
  case WSAEADDRNOTAVAIL: return EADDRNOTAVAIL;
  case WSAENETDOWN: return ENETDOWN;
  case WSAENETUNREACH: return ENETUNREACH;
  case WSAENETRESET: return ENETRESET;
  case WSAECONNABORTED: return ECONNABORTED;
  case WSAECONNRESET: return ECONNRESET;
  case WSAENOBUFS: return ENOBUFS;
  case WSAEISCONN: return EISCONN;
  case WSAENOTCONN: return ENOTCONN;
  case WSAESHUTDOWN: return EPIPE;
  case WSAETIMEDOUT: return ETIMEDOUT;
  case WSAECONNREFUSED: return ECONNREFUSED;
  case WSAEHOSTUNREACH: return EHOSTUNREACH;
  default: return EIO;
  }
}
static int fsh_win_failed(void) {
  errno = fsh_win_errno(WSAGetLastError());
  return -1;
}

static int fsh_win_socket(int domain, int type, int protocol) {
  SOCKET s = WSASocketW(domain, type, protocol, NULL, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);
  if (s == INVALID_SOCKET) return fsh_win_failed();
  fsh_win_socket_add((int)s);
  return (int)s;
}
static int fsh_win_accept(int fd, struct sockaddr *at, socklen_t *n) {
  SOCKET s = accept((SOCKET)fd, at, n);
  if (s == INVALID_SOCKET) return fsh_win_failed();
  fsh_win_socket_add((int)s);
  return (int)s;
}
static int fsh_win_close(int fd) {
  if (!fsh_win_is_socket(fd)) return _close(fd);
  fsh_win_socket_remove(fd);
  return closesocket((SOCKET)fd) == 0 ? 0 : fsh_win_failed();
}
static ssize_t fsh_win_read(int fd, void *data, size_t n) {
  if (!fsh_win_is_socket(fd)) return _read(fd, data, (unsigned)(n > INT_MAX ? INT_MAX : n));
  int got = recv((SOCKET)fd, data, (int)(n > INT_MAX ? INT_MAX : n), 0);
  return got >= 0 ? got : fsh_win_failed();
}
static ssize_t fsh_win_write(int fd, const void *data, size_t n) {
  if (!fsh_win_is_socket(fd)) return _write(fd, data, (unsigned)(n > INT_MAX ? INT_MAX : n));
  int put = send((SOCKET)fd, data, (int)(n > INT_MAX ? INT_MAX : n), 0);
  return put >= 0 ? put : fsh_win_failed();
}
static ssize_t fsh_win_recv(int fd, void *data, size_t n, int flags) {
  int got = recv((SOCKET)fd, data, (int)(n > INT_MAX ? INT_MAX : n), flags);
  return got >= 0 ? got : fsh_win_failed();
}
static ssize_t fsh_win_send(int fd, const void *data, size_t n, int flags) {
  int put = send((SOCKET)fd, data, (int)(n > INT_MAX ? INT_MAX : n), flags);
  return put >= 0 ? put : fsh_win_failed();
}
static ssize_t fsh_win_sendto(int fd, const void *data, size_t n, int flags, const struct sockaddr *to, socklen_t len) {
  int put = sendto((SOCKET)fd, data, (int)n, flags, to, len);
  return put >= 0 ? put : fsh_win_failed();
}
static ssize_t fsh_win_recvfrom(int fd, void *data, size_t n, int flags, struct sockaddr *from, socklen_t *len) {
  int got = recvfrom((SOCKET)fd, data, (int)n, flags, from, len);
  return got >= 0 ? got : fsh_win_failed();
}
static int fsh_win_connect(int fd, const struct sockaddr *at, socklen_t n) {
  if (connect((SOCKET)fd, at, n) == 0) return 0;
  int e = WSAGetLastError();
  errno = e == WSAEWOULDBLOCK ? EINPROGRESS : fsh_win_errno(e);
  return -1;
}
static int fsh_win_bind(int fd, const struct sockaddr *at, socklen_t n) {
  return bind((SOCKET)fd, at, n) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_listen(int fd, int backlog) {
  return listen((SOCKET)fd, backlog) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_shutdown(int fd, int how) {
  return shutdown((SOCKET)fd, how) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_getsockname(int fd, struct sockaddr *at, socklen_t *n) {
  return getsockname((SOCKET)fd, at, n) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_getpeername(int fd, struct sockaddr *at, socklen_t *n) {
  return getpeername((SOCKET)fd, at, n) == 0 ? 0 : fsh_win_failed();
}
// Winsock takes a send or receive timeout as milliseconds, not a timeval.
static int fsh_win_setsockopt(int fd, int level, int name, const void *value, socklen_t n) {
  if (level == SOL_SOCKET && (name == SO_RCVTIMEO || name == SO_SNDTIMEO) && n == sizeof(struct timeval)) {
    const struct timeval *t = value;
    DWORD ms = (DWORD)(t->tv_sec * 1000 + t->tv_usec / 1000);
    return setsockopt((SOCKET)fd, level, name, (const char *)&ms, sizeof ms) == 0 ? 0 : fsh_win_failed();
  }
  // SO_REUSEADDR on Windows lets another socket take a port in use; exclusive use is the default
  // the runtime wants.
  if (level == SOL_SOCKET && name == SO_REUSEADDR) return 0;
  return setsockopt((SOCKET)fd, level, name, (const char *)value, n) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_getsockopt(int fd, int level, int name, void *value, socklen_t *n) {
  return getsockopt((SOCKET)fd, level, name, (char *)value, n) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_ioctl(int fd, unsigned long request, ...) {
  va_list args;
  va_start(args, request);
  void *arg = va_arg(args, void *);
  va_end(args);
  if (request != (unsigned long)FIONREAD && request != (unsigned long)FIONBIO) {
    errno = ENOTTY;
    return -1;
  }
  return ioctlsocket((SOCKET)fd, (long)request, (u_long *)arg) == 0 ? 0 : fsh_win_failed();
}
static int fsh_win_poll(struct pollfd *fds, unsigned long n, int ms) {
  int ready = WSAPoll(fds, n, ms);
  return ready >= 0 ? ready : fsh_win_failed();
}

#define F_GETFD 1
#define F_SETFD 2
#define F_GETFL 3
#define F_SETFL 4
#define F_DUPFD_CLOEXEC 1030
#define FD_CLOEXEC 1
#define O_NONBLOCK 0x10000000
#define O_CLOEXEC _O_NOINHERIT
#define O_SYNC 0
#define O_NOFOLLOW 0
#define SOCK_CLOEXEC 0
#define SHUT_RD SD_RECEIVE
#define SHUT_WR SD_SEND
#define SHUT_RDWR SD_BOTH
#define MSG_NOSIGNAL_FSH 0
// A socket's blocking mode is all that F_SETFL changes; Windows handles aren't inherited unless
// asked, so close-on-exec is already so.
static int fsh_win_fcntl(int fd, int command, ...) {
  va_list args;
  va_start(args, command);
  long value = va_arg(args, long);
  va_end(args);
  int socket = fsh_win_is_socket(fd);
  switch (command) {
  case F_GETFD:
    return socket || _get_osfhandle(fd) != -1 ? 0 : (errno = EBADF, -1);
  case F_SETFD:
  case F_GETFL:
    return 0;
  case F_SETFL: {
    if (!socket) return 0;
    u_long on = (value & O_NONBLOCK) != 0;
    return ioctlsocket((SOCKET)fd, FIONBIO, &on) == 0 ? 0 : fsh_win_failed();
  }
  case F_DUPFD_CLOEXEC:
    return _dup(fd);
  }
  errno = EINVAL;
  return -1;
}

static int fsh_win_pipe(int fds[2]) {
  return _pipe(fds, 65536, _O_BINARY | _O_NOINHERIT);
}
static int fsh_win_pipe2(int fds[2], int flags) {
  return fsh_win_pipe(fds);
}

// A stat with nanosecond times, as the runtime reads them; Windows keeps 100ns ticks.
struct fsh_win_stat {
  dev_t st_dev;
  ino_t st_ino;
  unsigned short st_mode;
  short st_nlink;
  short st_uid;
  short st_gid;
  dev_t st_rdev;
  int64_t st_size;
  struct timespec st_atim, st_mtim, st_ctim, st_birthtim;
  int64_t st_blksize, st_blocks;
};
static void fsh_win_times(struct fsh_win_stat *out, const struct _stat64 *in) {
  out->st_dev = in->st_dev;
  out->st_ino = in->st_ino;
  out->st_mode = in->st_mode;
  out->st_nlink = in->st_nlink;
  out->st_uid = in->st_uid;
  out->st_gid = in->st_gid;
  out->st_rdev = in->st_rdev;
  out->st_size = in->st_size;
  out->st_atim = (struct timespec){ in->st_atime, 0 };
  out->st_mtim = (struct timespec){ in->st_mtime, 0 };
  out->st_ctim = (struct timespec){ in->st_ctime, 0 };
  out->st_birthtim = out->st_ctim;
  out->st_blksize = 4096;
  out->st_blocks = (in->st_size + 511) / 512;
}
// The 100ns ticks since 1601 a handle's times are in, as seconds and nanoseconds since 1970.
static struct timespec fsh_win_filetime(FILETIME t) {
  int64_t ticks = ((int64_t)t.dwHighDateTime << 32 | t.dwLowDateTime) - 116444736000000000LL;
  return (struct timespec){ (time_t)(ticks / 10000000), (long)(ticks % 10000000) * 100 };
}
static void fsh_win_exact(struct fsh_win_stat *out, HANDLE h) {
  FILETIME made, read, written;
  if (h == INVALID_HANDLE_VALUE || !GetFileTime(h, &made, &read, &written)) return;
  out->st_atim = fsh_win_filetime(read);
  out->st_mtim = fsh_win_filetime(written);
  out->st_ctim = out->st_mtim;
  out->st_birthtim = fsh_win_filetime(made);
}
static int fsh_win_fstat(int fd, struct fsh_win_stat *out) {
  struct _stat64 in;
  if (_fstat64(fd, &in) != 0) return -1;
  fsh_win_times(out, &in);
  fsh_win_exact(out, (HANDLE)_get_osfhandle(fd));
  return 0;
}
static int fsh_win_stat(const char *path, struct fsh_win_stat *out) {
  struct _stat64 in;
  if (_stat64(path, &in) != 0) return -1;
  fsh_win_times(out, &in);
  HANDLE h = CreateFileA(path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  fsh_win_exact(out, h);
  if (h != INVALID_HANDLE_VALUE) CloseHandle(h);
  return 0;
}
#define S_ISLNK(m) 0
#define S_IFLNK 0120000
#define S_ISSOCK(m) 0

static char *fsh_win_realpath(const char *path, char *out) {
  DWORD attributes = GetFileAttributesA(path);
  if (attributes == INVALID_FILE_ATTRIBUTES) {
    errno = ENOENT;
    return NULL;
  }
  char *made = _fullpath(out, path, PATH_MAX);
  if (!made) return NULL;
  for (char *p = made; *p; p++) if (*p == '\\') *p = '/';
  return made;
}

static ssize_t fsh_win_pread(int fd, void *data, size_t n, int64_t at) {
  OVERLAPPED place = { 0 };
  place.Offset = (DWORD)at;
  place.OffsetHigh = (DWORD)(at >> 32);
  DWORD got = 0;
  if (ReadFile((HANDLE)_get_osfhandle(fd), data, (DWORD)(n > 0x7fffffff ? 0x7fffffff : n), &got, &place)) return got;
  if (GetLastError() == ERROR_HANDLE_EOF) return 0;
  errno = EIO;
  return -1;
}
static ssize_t fsh_win_pwrite(int fd, const void *data, size_t n, int64_t at) {
  OVERLAPPED place = { 0 };
  place.Offset = (DWORD)at;
  place.OffsetHigh = (DWORD)(at >> 32);
  DWORD put = 0;
  if (WriteFile((HANDLE)_get_osfhandle(fd), data, (DWORD)(n > 0x7fffffff ? 0x7fffffff : n), &put, &place)) return put;
  errno = EIO;
  return -1;
}
static int fsh_win_fsync(int fd) { return _commit(fd); }
static int fsh_win_ftruncate(int fd, int64_t length) {
  errno = _chsize_s(fd, length);
  return errno == 0 ? 0 : -1;
}
static int fsh_win_fchmod(int fd, int mode) { return 0; }
static int fsh_win_fchown(int fd, int uid, int gid) { return 0; }
static int fsh_win_mkdir(const char *path, int mode) { return _mkdir(path); }
static int fsh_win_unsupported(void) {
  errno = ENOSYS;
  return -1;
}
#define readlink(path, out, n) (fsh_win_unsupported())
#define symlink(from, to) (CreateSymbolicLinkA(to, from, SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE) ? 0 : (errno = EPERM, -1))
#define link(from, to) (CreateHardLinkA(to, from, NULL) ? 0 : (errno = EPERM, -1))
#define AT_FDCWD -100
#define AT_SYMLINK_NOFOLLOW 0x100
static int fsh_win_utimensat(int dir, const char *path, const struct timespec t[2], int flags) {
  struct __utimbuf64 times = { t[0].tv_sec, t[1].tv_sec };
  return _utime64(path, &times);
}
static int fsh_win_futimens(int fd, const struct timespec t[2]) {
  struct __utimbuf64 times = { t[0].tv_sec, t[1].tv_sec };
  return _futime64(fd, &times);
}

static struct tm *gmtime_r(const time_t *t, struct tm *out) { return gmtime_s(out, t) == 0 ? out : NULL; }
static struct tm *localtime_r(const time_t *t, struct tm *out) { return localtime_s(out, t) == 0 ? out : NULL; }
#define flockfile(f) _lock_file(f)
#define funlockfile(f) _unlock_file(f)
#define ftrylockfile(f) (_lock_file(f), 0)
static int unsetenv(const char *name) { return _putenv_s(name, ""); }
static int setenv(const char *name, const char *value, int overwrite) {
  if (!overwrite && getenv(name)) return 0;
  return _putenv_s(name, value);
}

NTSTATUS WINAPI BCryptGenRandom(void *algorithm, unsigned char *at, ULONG count, ULONG flags);
static ssize_t getrandom(void *at, size_t count, unsigned flags) {
  return BCryptGenRandom(NULL, at, (ULONG)count, 2) == 0 ? (ssize_t)count : (errno = EIO, -1);
}
static int getentropy(void *at, size_t count) { return getrandom(at, count, 0) == (ssize_t)count ? 0 : -1; }

#define _SC_NPROCESSORS_ONLN 84
static long sysconf(int name) {
  SYSTEM_INFO info;
  GetSystemInfo(&info);
  return name == _SC_NPROCESSORS_ONLN ? (long)info.dwNumberOfProcessors : -1;
}

// The home directory is the profile's.
struct passwd { char *pw_name; char *pw_dir; };
static int getuid(void) { return 0; }
static int getpwuid_r(int uid, struct passwd *pw, char *buffer, size_t size, struct passwd **found) {
  const char *home = getenv("USERPROFILE");
  *found = NULL;
  if (!home || strlen(home) >= size) return ENOENT;
  strcpy(buffer, home);
  pw->pw_dir = buffer;
  pw->pw_name = buffer;
  *found = pw;
  return 0;
}

// Ctrl-C reaches a console program as SIGINT, and Ctrl-Break as SIGBREAK; signal() is the
// whole of what the C runtime has.
#define SIGHUP 1
#define SIGQUIT 3
#define SIGTRAP 5
#define SIGBUS 7
#define SIGKILL 9
#define SIGUSR1 10
#define SIGUSR2 12
#define SIGPIPE 13
#define SIGALRM 14
#define SIGCHLD 17
#define SIGCONT 18
#define SIGSTOP 19
#define SIGTSTP 20
#define SIGTTIN 26
#define SIGTTOU 27
#define SIGURG 23
#define SIGXCPU 24
#define SIGXFSZ 25
#define SIGVTALRM 28
#define SIGPROF 29
#define SIGWINCH 30
#define SIGIO 31
#define SIGSYS 32
struct sigaction { void (*sa_handler)(int); sigset_t sa_mask; int sa_flags; };
#define SA_RESTART 0
#define SIG_BLOCK 0
#define SIG_SETMASK 2
static int sigemptyset(sigset_t *set) { *set = 0; return 0; }
static int sigaddset(sigset_t *set, int sig) { return 0; }
static int sigismember(const sigset_t *set, int sig) { return 0; }
static int sigpending(sigset_t *set) { *set = 0; return 0; }
static int sigwait(const sigset_t *set, int *sig) { return ENOSYS; }
static int pthread_sigmask_fsh(int how, const sigset_t *set, sigset_t *old) { if (old) *old = 0; return 0; }
#undef pthread_sigmask
#define pthread_sigmask pthread_sigmask_fsh
static int sigaction(int sig, const struct sigaction *a, struct sigaction *old) {
  if (sig != SIGINT && sig != SIGTERM && sig != SIGBREAK) return fsh_win_unsupported();
  return a && signal(sig, a->sa_handler) == SIG_ERR ? -1 : 0;
}
// Std calls these two by name, so the linker must find them.
int kill(int pid, int sig) { return fsh_win_unsupported(); }
int getloadavg(double *averages, int count) { return -1; }

// Child processes need CreateProcess, which isn't built yet: a spawn fails with ENOSYS.
#define WNOHANG 1
#define WIFEXITED(s) 1
#define WEXITSTATUS(s) ((s) >> 8 & 0xff)
#define WIFSIGNALED(s) 0
#define WTERMSIG(s) 0
static int waitpid(int pid, int *status, int options) { errno = ECHILD; return -1; }
typedef int posix_spawn_file_actions_t;
typedef int posix_spawnattr_t;
#define POSIX_SPAWN_SETPGROUP 2
#define posix_spawn_file_actions_init(a) 0
#define posix_spawn_file_actions_destroy(a) 0
#define posix_spawn_file_actions_adddup2(a, from, to) 0
#define posix_spawn_file_actions_addopen(a, fd, path, flags, mode) 0
#define posix_spawn_file_actions_addchdir_np(a, path) 0
#define posix_spawnattr_init(a) 0
#define posix_spawnattr_destroy(a) 0
#define posix_spawnattr_setflags(a, flags) 0
#define posix_spawnattr_setpgroup(a, group) 0
#define posix_spawn(pid, path, a, at, argv, envp) ENOSYS
#define posix_spawnp(pid, file, a, at, argv, envp) ENOSYS

// A tree removed depth first, as nftw walks it with FTW_DEPTH.
#define FTW_PHYS 1
#define FTW_DEPTH 8
#define FTW_F 0
#define FTW_D 1
#define FTW_DP 5
struct FTW { int base; int level; };
static int fsh_win_nftw(const char *path, int (*visit)(const char *, const struct fsh_win_stat *, int, struct FTW *), int open, int flags) {
  struct fsh_win_stat st;
  if (fsh_win_stat(path, &st) != 0) return -1;
  struct FTW at = { 0, 0 };
  if (S_ISDIR(st.st_mode)) {
    DIR *d = opendir(path);
    if (!d) return -1;
    struct dirent *e;
    while ((e = readdir(d))) {
      if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
      size_t n = strlen(path) + strlen(e->d_name) + 2;
      char *child = fsh_xmalloc(n);
      snprintf(child, n, "%s/%s", path, e->d_name);
      int r = fsh_win_nftw(child, visit, open, flags);
      free(child);
      if (r != 0) {
        closedir(d);
        return r;
      }
    }
    closedir(d);
    return visit(path, &st, FTW_DP, &at);
  }
  return visit(path, &st, FTW_F, &at);
}

#define close fsh_win_close
#define read fsh_win_read
#define write fsh_win_write
#define recv fsh_win_recv
#define send fsh_win_send
#define sendto fsh_win_sendto
#define recvfrom fsh_win_recvfrom
#define socket fsh_win_socket
#define accept fsh_win_accept
#define accept4(fd, at, n, flags) fsh_win_accept(fd, at, n)
#define connect fsh_win_connect
#define bind fsh_win_bind
#define listen fsh_win_listen
#define shutdown fsh_win_shutdown
#define getsockname fsh_win_getsockname
#define getpeername fsh_win_getpeername
#define setsockopt fsh_win_setsockopt
#define getsockopt fsh_win_getsockopt
#define ioctl fsh_win_ioctl
#define poll fsh_win_poll
#define fcntl fsh_win_fcntl
#define pipe fsh_win_pipe
#define pipe2 fsh_win_pipe2
#define stat fsh_win_stat
#define fstat fsh_win_fstat
#define lstat fsh_win_stat
#define realpath fsh_win_realpath
#define pread fsh_win_pread
#define pwrite fsh_win_pwrite
#define fsync fsh_win_fsync
#define fdatasync fsh_win_fsync
#define ftruncate fsh_win_ftruncate
#define fchmod fsh_win_fchmod
#define fchown fsh_win_fchown
#define mkdir fsh_win_mkdir
#define utimensat fsh_win_utimensat
#define futimens fsh_win_futimens
#define nftw fsh_win_nftw
struct inotify_event { int wd; uint32_t mask, cookie, len; char name[]; };
#define IN_MODIFY 2
#define IN_ATTRIB 4
#define IN_MOVED_FROM 64
#define IN_MOVED_TO 128
#define IN_CREATE 256
#define IN_DELETE 512
#define IN_DELETE_SELF 1024
#define IN_MOVE_SELF 2048
#define IN_IGNORED 0x8000
#define IN_ISDIR 0x40000000
#define IN_ONLYDIR 0x1000000
#define IN_CLOEXEC 0
#define IN_NONBLOCK 0
static int inotify_init1(int flags) { return fsh_win_unsupported(); }
static int inotify_add_watch(int q, const char *path, uint32_t mask) { return fsh_win_unsupported(); }
#else
#include <unistd.h>
#ifndef __wasi__
#include <pwd.h>
#endif
#if __has_include(<sys/random.h>)
#include <sys/random.h>
#else
// The iOS SDKs have no <sys/random.h>, though their libSystem has getentropy.
int getentropy(void *buffer, size_t size);
#endif
#include <sys/ioctl.h>
#include <ftw.h>
#ifndef __wasi__
#include <spawn.h>
#include <sys/file.h>
#include <sys/wait.h>
#endif
#include <poll.h>
#include <sys/socket.h>
#ifndef __wasi__
#include <sys/un.h>
#endif
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#endif
#ifdef __APPLE__
#include <netdb.h>
#include <sys/event.h>
#include <mach-o/dyld.h>
#elif defined(_WIN32)
#elif defined(__wasi__)
// WASI preview 1 has no processes, signals, users, name lookups, file watching or readiness
// polling beyond poll_oneoff, and wasi-libc declares none of them. They are given here as calls
// that fail with ENOSYS, so the runtime's code for them compiles unchanged, and a program that
// reaches one gets that error where it called. The reactors never start: the scheduler runs on one
// thread.
#include <sys/mman.h>
struct passwd { char *pw_name; char *pw_dir; };
static inline uid_t getuid(void) { return 0; }
static inline int getpwuid_r(uid_t uid, struct passwd *pw, char *buffer, size_t size, struct passwd **found) { *found = NULL; return ENOSYS; }
// Std calls these two by name, so the linker must find them.
int kill(pid_t pid, int sig) { errno = ENOSYS; return -1; }
int getloadavg(double *averages, int count) { return -1; }
static inline int fchown(int fd, uid_t uid, gid_t gid) { errno = ENOSYS; return -1; }
static inline char *mkdtemp(char *template) { errno = ENOSYS; return NULL; }
struct sigaction { void (*sa_handler)(int); sigset_t sa_mask; int sa_flags; };
#define SA_RESTART 0
static inline int sigemptyset(sigset_t *set) { *set = 0; return 0; }
static inline int sigaction(int sig, const struct sigaction *a, struct sigaction *old) { errno = ENOSYS; return -1; }
struct addrinfo { int ai_flags, ai_family, ai_socktype, ai_protocol; socklen_t ai_addrlen; struct sockaddr *ai_addr; char *ai_canonname; struct addrinfo *ai_next; };
#define EAI_NONAME -2
#define EAI_SYSTEM -11
static inline int getaddrinfo(const char *host, const char *port, const struct addrinfo *hints, struct addrinfo **found) { *found = NULL; return EAI_NONAME; }
static inline void freeaddrinfo(struct addrinfo *a) {}
static inline const char *gai_strerror(int code) { return "name lookups aren't available under WASI"; }
struct epoll_event { uint32_t events; union { void *ptr; int fd; uint64_t u64; } data; };
#define EPOLLIN 1
#define EPOLLOUT 4
#define EPOLLERR 8
#define EPOLLHUP 16
#define EPOLLONESHOT (1u << 30)
#define EPOLL_CTL_ADD 1
#define EPOLL_CTL_DEL 2
#define EPOLL_CTL_MOD 3
#define EPOLL_CLOEXEC 0
static inline int epoll_create1(int flags) { errno = ENOSYS; return -1; }
static inline int epoll_ctl(int q, int op, int fd, struct epoll_event *e) { errno = ENOSYS; return -1; }
static inline int epoll_wait(int q, struct epoll_event *e, int n, int ms) { errno = ENOSYS; return -1; }
#define EFD_NONBLOCK 0
#define EFD_CLOEXEC 0
static inline int eventfd(unsigned value, int flags) { errno = ENOSYS; return -1; }
struct inotify_event { int wd; uint32_t mask, cookie, len; char name[]; };
#define IN_MODIFY 2
#define IN_ATTRIB 4
#define IN_MOVED_FROM 64
#define IN_MOVED_TO 128
#define IN_CREATE 256
#define IN_DELETE 512
#define IN_DELETE_SELF 1024
#define IN_MOVE_SELF 2048
#define IN_IGNORED 0x8000
#define IN_ISDIR 0x40000000
#define IN_ONLYDIR 0x1000000
#define IN_CLOEXEC 0
#define IN_NONBLOCK 0
static inline int inotify_init1(int flags) { errno = ENOSYS; return -1; }
static inline int inotify_add_watch(int q, const char *path, uint32_t mask) { errno = ENOSYS; return -1; }
static inline int inotify_rm_watch(int q, int wd) { errno = ENOSYS; return -1; }
#define EAI_AGAIN -3
#define SIG_BLOCK 0
#define SIG_SETMASK 2
static inline int sigaddset(sigset_t *set, int sig) { return 0; }
static inline int sigismember(const sigset_t *set, int sig) { return 0; }
static inline int sigpending(sigset_t *set) { *set = 0; return 0; }
static inline int sigwait(const sigset_t *set, int *sig) { return ENOSYS; }
static inline int pthread_sigmask(int how, const sigset_t *set, sigset_t *old) { if (old) *old = 0; return 0; }
#define WNOHANG 1
#define WIFEXITED(s) 1
#define WEXITSTATUS(s) ((s) >> 8 & 0xff)
#define WIFSIGNALED(s) 0
#define WTERMSIG(s) 0
static inline pid_t waitpid(pid_t pid, int *status, int options) { errno = ECHILD; return -1; }
typedef int posix_spawn_file_actions_t;
typedef int posix_spawnattr_t;
#define POSIX_SPAWN_SETPGROUP 2
static inline int posix_spawn_file_actions_init(posix_spawn_file_actions_t *a) { return 0; }
static inline int posix_spawn_file_actions_destroy(posix_spawn_file_actions_t *a) { return 0; }
static inline int posix_spawn_file_actions_adddup2(posix_spawn_file_actions_t *a, int from, int to) { return 0; }
static inline int posix_spawn_file_actions_addopen(posix_spawn_file_actions_t *a, int fd, const char *path, int flags, mode_t mode) { return 0; }
static inline int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *a, const char *path) { return 0; }
static inline int posix_spawnattr_init(posix_spawnattr_t *a) { return 0; }
static inline int posix_spawnattr_destroy(posix_spawnattr_t *a) { return 0; }
static inline int posix_spawnattr_setflags(posix_spawnattr_t *a, short flags) { return 0; }
static inline int posix_spawnattr_setpgroup(posix_spawnattr_t *a, pid_t group) { return 0; }
static inline int posix_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *a, const posix_spawnattr_t *at, char *const argv[], char *const envp[]) { return ENOSYS; }
static inline int posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *a, const posix_spawnattr_t *at, char *const argv[], char *const envp[]) { return ENOSYS; }
#ifndef SO_REUSEADDR
#define SO_REUSEADDR 2
#endif
#ifndef SO_ERROR
#define SO_ERROR 4
#endif
#ifndef SO_SNDBUF
#define SO_SNDBUF 7
#endif
#ifndef SO_ACCEPTCONN
#define SO_ACCEPTCONN 30
#endif
#ifndef SO_RCVTIMEO
#define SO_RCVTIMEO 66
#endif
#ifndef SO_SNDTIMEO
#define SO_SNDTIMEO 67
#endif
// wasi-libc declares the socket calls for wasip2, which has sockets, and not for wasip1. Its
// sockaddr_un has no path, so the runtime's Unix socket code gets one of its own, which no call
// there accepts.
#ifdef __wasip2__
#define sockaddr_un fsh_sockaddr_un
#else
static inline int socket(int domain, int type, int protocol) { errno = ENOSYS; return -1; }
static inline int bind(int fd, const struct sockaddr *at, socklen_t n) { errno = ENOSYS; return -1; }
static inline int listen(int fd, int backlog) { errno = ENOSYS; return -1; }
static inline int connect(int fd, const struct sockaddr *at, socklen_t n) { errno = ENOSYS; return -1; }
static inline int setsockopt(int fd, int level, int name, const void *value, socklen_t n) { errno = ENOSYS; return -1; }
static inline int getsockname(int fd, struct sockaddr *at, socklen_t *n) { errno = ENOSYS; return -1; }
static inline int getpeername(int fd, struct sockaddr *at, socklen_t *n) { errno = ENOSYS; return -1; }
static inline ssize_t sendto(int fd, const void *data, size_t n, int flags, const struct sockaddr *to, socklen_t len) { errno = ENOSYS; return -1; }
static inline ssize_t recvfrom(int fd, void *data, size_t n, int flags, struct sockaddr *from, socklen_t *len) { errno = ENOSYS; return -1; }
#endif
struct sockaddr_un { sa_family_t sun_family; char sun_path[108]; };
#else
#include <netdb.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#endif

// Opens a FILE stream with close-on-exec set atomically so no concurrent child spawn inherits
// the descriptor. Supports "r", "rb", "w", "wb", "a", and "ab".
static inline __attribute__((unused)) FILE *fsh_fopen_cloexec(const char *path, const char *mode) {
  int flags = 0;
  if (mode[0] == 'r') flags = O_RDONLY;
  else if (mode[0] == 'w') flags = O_WRONLY | O_CREAT | O_TRUNC;
  else if (mode[0] == 'a') flags = O_WRONLY | O_CREAT | O_APPEND;
  else {
    errno = EINVAL;
    return NULL;
  }
#ifdef O_CLOEXEC
  flags |= O_CLOEXEC;
#endif
#ifdef _WIN32
  if (strchr(mode, 'b')) flags |= _O_BINARY;
#endif
  int fd = open(path, flags, 0666);
  if (fd < 0) return NULL;
#if !defined(O_CLOEXEC) && !defined(_WIN32) && !defined(__wasi__)
  fcntl(fd, F_SETFD, FD_CLOEXEC);
#endif
  FILE *f = fdopen(fd, mode);
  if (!f) {
    int saved = errno;
    close(fd);
    errno = saved;
  }
  return f;
}

// Creates a pipe with close-on-exec set on both ends, atomically via pipe2 where available.
static inline __attribute__((unused)) int fsh_pipe_cloexec(int fds[2]) {
#if defined(__linux__) || defined(_WIN32)
  return pipe2(fds, O_CLOEXEC);
#else
  if (pipe(fds) != 0) return -1;
#ifndef __wasi__
  fcntl(fds[0], F_SETFD, FD_CLOEXEC);
  fcntl(fds[1], F_SETFD, FD_CLOEXEC);
#endif
  return 0;
#endif
}

// Tasks run on several threads, so everything they share is counted atomically.
static int64_t fsh_live = 0;
// Every block allocated while counting, and how many of those came before `main` began, as
// FISH_ALLOCS=1 reports: a top-level constant's constructor runs at load, not in `main`.
static int64_t fsh_allocated = 0;
static int64_t fsh_allocated_before_main = 0;
// Whether blocks are counted, -1 until the first allocation asks. Only a leak report reads the
// count, and one counter every thread writes at each allocation and free slows a server down, so
// a program not asked for its leaks counts nothing. A top-level const's constructor may allocate
// before any of this file's run, which is why the first allocation reads the environment.
#if defined(FSH_LEAK_SITES) || defined(FSH_CHECK_OWNERSHIP)
static int32_t fsh_counting = 1;
#else
static int32_t fsh_counting = -1;
#endif

// FISH_LEAK_CHECK=1, which `fishc test` gives each test it checks, counts blocks as FISH_LEAKS=1
// does, and also reports tasks still running when main ended and files left open.
static int32_t fsh_leak_check_asked(void) {
  const char *check = getenv("FISH_LEAK_CHECK");
  return check && check[0] == '1';
}

// FISH_STATS=1's figures, printed at exit: it counts blocks as FISH_LEAKS does, and also the bytes
// live and their peak, -1 until read. A --leaks build counts from the start without reading
// FISH_LEAKS, so this is read on its own, once, from the first counted allocation.
static int32_t fsh_stats = -1;
static int64_t fsh_heap_bytes = 0, fsh_heap_peak = 0;
// Tasks made, the timer task not among them; an async main is one, which the report leaves out.
static int64_t fsh_tasks_spawned = 0;

static int32_t fsh_stats_on(void) {
  int32_t on = __atomic_load_n(&fsh_stats, __ATOMIC_RELAXED);
  if (on < 0) {
    const char *asked = getenv("FISH_STATS");
    on = asked && asked[0] == '1';
    __atomic_store_n(&fsh_stats, on, __ATOMIC_RELAXED);
  }
  return on;
}

static int32_t fsh_counts(void) {
  int32_t counting = __atomic_load_n(&fsh_counting, __ATOMIC_RELAXED);
  if (counting < 0) {
    const char *check = getenv("FISH_LEAKS");
    const char *allocs = getenv("FISH_ALLOCS");
    counting = (check && check[0] == '1') || fsh_leak_check_asked() || (allocs && allocs[0] == '1') || fsh_stats_on();
    __atomic_store_n(&fsh_counting, counting, __ATOMIC_RELAXED);
  }
  return counting;
}
// Set when the program ends with tasks still running, whose memory is never freed.
static int32_t fsh_abandoned = 0;
// Whether this run is a test's that FISH_LEAK_CHECK asked to check, and how many tasks were still
// running when main ended, dropped where they stopped.
static int32_t fsh_test_checks = 0;
static int64_t fsh_tasks_left = 0;

#if !defined(_WIN32) && !defined(__wasi__)
// Only descriptors below FSH_FDS are checked: one a test leaves open above it goes unseen.
#define FSH_FDS 1024
// The descriptors open as the program started, which it was handed rather than opened.
static uint8_t fsh_fds_before[FSH_FDS];
#endif

// Read before main and before any thread, so the variable can be taken out of the environment:
// a program the test runs is not checked as the test is. Blocks are counted from the first, which
// may come before this from a top-level const, as fsh_counts reads the same variable.
__attribute__((constructor)) static void fsh_leak_check_start(void) {
  if (!fsh_leak_check_asked()) return;
  unsetenv("FISH_LEAK_CHECK");
  fsh_test_checks = 1;
  __atomic_store_n(&fsh_counting, 1, __ATOMIC_RELAXED);
#if !defined(_WIN32) && !defined(__wasi__)
  for (int fd = 0; fd < FSH_FDS; fd++) fsh_fds_before[fd] = fcntl(fd, F_GETFD) != -1;
#endif
}

// What a checked test left behind besides blocks, on stderr: tasks still running when main ended,
// and descriptors it opened and never closed, by number.
static void fsh_left_report(void) {
  if (fsh_tasks_left > 0) fprintf(stderr, "fish: left %lld task%s running when main ended\n", (long long)fsh_tasks_left, fsh_tasks_left == 1 ? "" : "s");
#if !defined(_WIN32) && !defined(__wasi__)
  int64_t open = 0;
  for (int fd = 0; fd < FSH_FDS; fd++) open += !fsh_fds_before[fd] && fcntl(fd, F_GETFD) != -1;
  if (open == 0) return;
  fprintf(stderr, "fish: left %lld file%s open:", (long long)open, open == 1 ? "" : "s");
  for (int fd = 0; fd < FSH_FDS; fd++) if (!fsh_fds_before[fd] && fcntl(fd, F_GETFD) != -1) fprintf(stderr, " fd %d", fd);
  fputc('\n', stderr);
#endif
}
// File jobs the blocking pool holds, whose memory is still live when a program ends mid-read.
static int64_t fsh_pool_busy = 0;
// Set once runtime teardown begins; checked before injecting tasks or aborting process.shutdown.
static int32_t fsh_stopping = 0;
// Set while fsh_shutdown_watch is aborting process.shutdown.
static int32_t fsh_shutdown_busy = 0;

#ifdef FSH_HEAP_PROFILE
// A --heap-profile build's blocks each start with a header saying how big the block is and, for
// the sampled few, which stack the profile charged it to, so a free can take it back.
typedef struct fsh_hblock { int64_t stack; int64_t size; } fsh_hblock;
static void fsh_heap_alloc(fsh_hblock *h);
static void fsh_heap_free(fsh_hblock *h);
#endif

#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define FSH_ASAN 1
void __asan_handle_no_return(void);
#endif
#endif

#ifdef FSH_LEAK_SITES
// A --leaks build's blocks each start with a header naming the allocation's site, on one list
// the report walks at exit. Its size keeps the block after it 16-byte aligned, as malloc's is.
typedef struct fsh_block { const char *site; const char *name; int64_t size; struct fsh_block *prev, *next; int64_t pad; } fsh_block;
static fsh_block fsh_blocks = { NULL, NULL, 0, &fsh_blocks, &fsh_blocks, 0 };
static pthread_mutex_t fsh_blocks_lock = PTHREAD_MUTEX_INITIALIZER;
static void fsh_site(fsh_block *b);
#endif

#ifdef FSH_CHECK_OWNERSHIP
// A `--sanitize ownership` build's blocks each start with a header saying whether the block is
// live, so a value dropped a second time, or read through a borrow after its drop, is caught where
// it happens, even when it happens to do no harm a sanitizer would see. A dropped block is kept
// among the last FSH_QUARANTINE dropped, its header saying so, before it is given back, so a second
// drop or a late read soon after still finds it; under AddressSanitizer its bytes are poisoned
// meanwhile, so a raw read of them is reported too. Its size keeps the block after it 16-byte
// aligned, as malloc's is.
#define FSH_LIVE 0x4c4956454f574e44ULL
#define FSH_DEAD 0x444541444f574e44ULL
#define FSH_QUARANTINE 4096
typedef struct fsh_oblock { uint64_t state; int64_t size; } fsh_oblock;
static fsh_oblock *fsh_dropped[FSH_QUARANTINE];
static int64_t fsh_dropped_next = 0;
#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define FSH_OWNED_ASAN 1
void __asan_poison_memory_region(void const volatile *addr, size_t size);
void __asan_unpoison_memory_region(void const volatile *addr, size_t size);
#endif
#endif

// Ends the program when `p`, a block fsh_rt_alloc gave, is not live. Safe Fish can't drop a value
// twice or read one after its drop, so this is a bug in the compiler or its runtime, reported as
// one rather than as a panic the program could catch.
_Noreturn static void fsh_ownership_bug(const char *what, const char *more) {
  fflush(stdout);
  fprintf(stderr, "fish: ownership: %s%s; safe Fish can't do this, so it is a bug in fishc, not in the program\n", what, more);
  abort();
}

static void fsh_check_live(const void *p, const char *what) {
  const fsh_oblock *o = (const fsh_oblock *)p - 1;
  if (o->state == FSH_LIVE) return;
  fsh_ownership_bug(what, o->state == FSH_DEAD ? "" : " (its block was never allocated by the runtime, or was overwritten)");
}

// Keeps a dropped block, giving back the oldest kept one, or NULL while there is room.
static fsh_oblock *fsh_quarantined(fsh_oblock *o) {
#ifdef FSH_OWNED_ASAN
  __asan_poison_memory_region(o + 1, (size_t)o->size);
#endif
  int64_t i = __atomic_fetch_add(&fsh_dropped_next, 1, __ATOMIC_RELAXED) % FSH_QUARANTINE;
  fsh_oblock *old = __atomic_exchange_n(&fsh_dropped[i], o, __ATOMIC_ACQ_REL);
#ifdef FSH_OWNED_ASAN
  if (old) __asan_unpoison_memory_region(old + 1, (size_t)old->size);
#endif
  return old;
}
#define FSH_OWNED(p, what) fsh_check_live(p, what)
#else
#define FSH_OWNED(p, what) ((void)0)
#endif

// A request's budget under serve's limits: what its tasks have allocated, how many tasks it has
// spawned (its handler's own included), and the CPU its tasks' polls took, against the limits
// given, 0 for none. The task running when it is entered, and every task spawned from one holding
// it, holds a count on it. Going over is noted where it happens, an allocation or a spawn, and
// acted on when the poll it happened in ends, where no lock is held: the request's signal aborts.
typedef struct fsh_budget {
  int64_t refs;
  int64_t bytes, allocs, tasks, cpu_ns;
  int64_t max_bytes, max_tasks, max_cpu_ns;
  // Which limit went first: 1 bytes, 2 tasks, 3 CPU; and whether the signal was aborted for it.
  int32_t over, aborted;
  struct fsh_signal *signal;
  int64_t answered; // Set once the request's handler has.
} fsh_budget;
static _Thread_local fsh_budget *fsh_budget_now = NULL;

static void fsh_budget_over(fsh_budget *b, int32_t which) {
  int32_t none = 0;
  __atomic_compare_exchange_n(&b->over, &none, which, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

static void fsh_budget_charge(fsh_budget *b, int64_t size) {
  __atomic_add_fetch(&b->allocs, 1, __ATOMIC_RELAXED);
  if (__atomic_add_fetch(&b->bytes, size, __ATOMIC_RELAXED) > b->max_bytes && b->max_bytes > 0) fsh_budget_over(b, 1);
}

// A debug-build `@budget({ bytes })` frame on a function or async task. Sync functions keep their
// frame on the stack; async functions keep theirs in a per-frame map across `await` suspends.
typedef struct fsh_alloc_budget {
  const char *name;
  int64_t limit;
  int64_t current;
  int64_t peak;
  struct fsh_alloc_budget *parent;
} fsh_alloc_budget;
static _Thread_local fsh_alloc_budget *fsh_alloc_budget_now = NULL;
static _Thread_local int32_t fsh_in_alloc_budget_panic = 0;
static void fsh_alloc_budget_charge(int64_t size, void *free_on_panic);
static void fsh_alloc_budget_uncharge(int64_t size);

// What fsh_rt_alloc's blocks come from: the system's malloc, or the allocator --allocator names.
// jemalloc's mallocx is taken over its malloc, which on macOS may not be the one a call binds to;
// it refuses a size of 0, which malloc allows.
#if defined(FSH_ALLOC_MIMALLOC)
#include <mimalloc.h>
#define fsh_malloc(n) mi_malloc(n)
#define fsh_free(p) mi_free(p)
#elif defined(FSH_ALLOC_JEMALLOC)
#include <jemalloc/jemalloc.h>
#define fsh_malloc(n) mallocx((n) ? (size_t)(n) : 1, 0)
#define fsh_free(p) dallocx(p, 0)
#elif defined(FSH_ALLOC_FISH)
extern void *fsh_fish_alloc(int64_t size);
extern void fsh_fish_free(void *p);
extern int64_t fsh_fish_usable_size(void *p);
extern void *fsh_fish_alloc_thread_state(void);
extern void fsh_fish_alloc_thread_exit_state(void *state);
static _Thread_local int fsh_fish_tls_registered = 0;
#if defined(_WIN32)
static INIT_ONCE fsh_fish_fls_once = INIT_ONCE_STATIC_INIT;
static DWORD fsh_fish_fls_index = FLS_OUT_OF_INDEXES;
static VOID WINAPI fsh_fish_fls_dtor(PVOID arg) {
  fsh_fish_tls_registered = 0;
  if (arg) fsh_fish_alloc_thread_exit_state(arg);
}
static BOOL CALLBACK fsh_fish_fls_init(PINIT_ONCE once, PVOID param, PVOID *ctx) {
  (void)once;
  (void)param;
  (void)ctx;
  fsh_fish_fls_index = FlsAlloc(fsh_fish_fls_dtor);
  return TRUE;
}
static inline void fsh_fish_alloc_register_thread(void) {
  if (!fsh_fish_tls_registered) {
    void *state = fsh_fish_alloc_thread_state();
    if (state) {
      fsh_fish_tls_registered = 1;
      InitOnceExecuteOnce(&fsh_fish_fls_once, fsh_fish_fls_init, NULL, NULL);
      if (fsh_fish_fls_index != FLS_OUT_OF_INDEXES)
        FlsSetValue(fsh_fish_fls_index, state);
    }
  }
}
#else
static pthread_once_t fsh_fish_tls_once = PTHREAD_ONCE_INIT;
static pthread_key_t fsh_fish_tls_key;
static void fsh_fish_tls_dtor(void *arg) {
  fsh_fish_tls_registered = 0;
  if (arg) fsh_fish_alloc_thread_exit_state(arg);
}
static void fsh_fish_tls_init(void) {
  pthread_key_create(&fsh_fish_tls_key, fsh_fish_tls_dtor);
}
static inline void fsh_fish_alloc_register_thread(void) {
  if (!fsh_fish_tls_registered) {
    void *state = fsh_fish_alloc_thread_state();
    if (state) {
      fsh_fish_tls_registered = 1;
      pthread_once(&fsh_fish_tls_once, fsh_fish_tls_init);
      pthread_setspecific(fsh_fish_tls_key, state);
    }
  }
}
#endif
static inline void *fsh_fish_malloc_entry(size_t n) {
  fsh_fish_alloc_register_thread();
  return fsh_fish_alloc((int64_t)n);
}
#define fsh_malloc(n) fsh_fish_malloc_entry(n)
#define fsh_free(p) fsh_fish_free(p)
#else
#define fsh_malloc(n) malloc(n)
#define fsh_free(p) free(p)
#endif

// The bytes the allocator gave a block, which may be more than were asked for, for FISH_STATS's
// peak heap; a free knows only the block.
#if defined(FSH_ALLOC_MIMALLOC)
#define fsh_block_bytes(p) (int64_t)mi_usable_size(p)
#elif defined(FSH_ALLOC_JEMALLOC)
#define fsh_block_bytes(p) (int64_t)sallocx(p, 0)
#elif defined(FSH_ALLOC_FISH)
#define fsh_block_bytes(p) fsh_fish_usable_size(p)
#elif defined(__APPLE__)
#include <malloc/malloc.h>
#define fsh_block_bytes(p) (int64_t)malloc_size(p)
#elif defined(_WIN32)
#define fsh_block_bytes(p) (int64_t)_msize(p)
#else
#include <malloc.h>
#define fsh_block_bytes(p) (int64_t)malloc_usable_size(p)
#endif

static void fsh_stats_alloc(void *raw) {
  int64_t live = __atomic_add_fetch(&fsh_heap_bytes, fsh_block_bytes(raw), __ATOMIC_RELAXED);
  int64_t peak = __atomic_load_n(&fsh_heap_peak, __ATOMIC_RELAXED);
  while (live > peak && !__atomic_compare_exchange_n(&fsh_heap_peak, &peak, live, 1, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {}
}

void *fsh_rt_alloc(int64_t size) {
#if defined(FSH_LEAK_SITES) || defined(FSH_HEAP_PROFILE) || defined(FSH_CHECK_OWNERSHIP)
  if (fsh_alloc_budget_now && !fsh_in_alloc_budget_panic && size > 0)
    fsh_alloc_budget_charge(size, NULL);
#endif
#ifdef FSH_LEAK_SITES
  // A size the header would overflow fails as one malloc can't give.
  fsh_block *b = size < 0 || size > INT64_MAX - (int64_t)sizeof(fsh_block) ? NULL : fsh_malloc(sizeof(fsh_block) + size);
  void *p = b ? b + 1 : NULL;
#elif defined(FSH_HEAP_PROFILE)
  fsh_hblock *h = size < 0 || size > INT64_MAX - (int64_t)sizeof(fsh_hblock) ? NULL : fsh_malloc(sizeof(fsh_hblock) + size);
  void *p = h ? h + 1 : NULL;
  if (h) {
    h->size = size;
    fsh_heap_alloc(h);
  }
#elif defined(FSH_CHECK_OWNERSHIP)
  fsh_oblock *o = size < 0 || size > INT64_MAX - (int64_t)sizeof(fsh_oblock) ? NULL : fsh_malloc(sizeof(fsh_oblock) + size);
  void *p = o ? o + 1 : NULL;
  if (o) {
    o->state = FSH_LIVE;
    o->size = size;
  }
#else
  void *p = size < 0 ? NULL : fsh_malloc(size);
#endif
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
#if !defined(FSH_LEAK_SITES) && !defined(FSH_HEAP_PROFILE) && !defined(FSH_CHECK_OWNERSHIP)
  if (fsh_alloc_budget_now && !fsh_in_alloc_budget_panic) {
    int64_t charged = fsh_block_bytes(p);
    if (charged > 0) fsh_alloc_budget_charge(charged, p);
  }
#endif
  if (fsh_counts()) {
    __atomic_fetch_add(&fsh_live, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(&fsh_allocated, 1, __ATOMIC_RELAXED);
#ifdef FSH_LEAK_SITES
    if (fsh_stats_on()) fsh_stats_alloc(b);
#elif defined(FSH_HEAP_PROFILE)
    if (fsh_stats_on()) fsh_stats_alloc(h);
#elif defined(FSH_CHECK_OWNERSHIP)
    if (fsh_stats_on()) fsh_stats_alloc(o);
#else
    if (fsh_stats_on()) fsh_stats_alloc(p);
#endif
  }
  if (fsh_budget_now) fsh_budget_charge(fsh_budget_now, size);
#ifdef FSH_LEAK_SITES
  fsh_site(b);
  b->size = size;
  pthread_mutex_lock(&fsh_blocks_lock);
  b->prev = &fsh_blocks;
  b->next = fsh_blocks.next;
  b->next->prev = b;
  fsh_blocks.next = b;
  pthread_mutex_unlock(&fsh_blocks_lock);
#endif
  return p;
}

void fsh_rt_free(void *p) {
  if (!p) return;
  int32_t counted = fsh_counts();
  if (counted) __atomic_fetch_sub(&fsh_live, 1, __ATOMIC_RELAXED);
#ifdef FSH_LEAK_SITES
  fsh_block *b = (fsh_block *)p - 1;
  int64_t freed_bytes = b->size;
  pthread_mutex_lock(&fsh_blocks_lock);
  b->prev->next = b->next;
  b->next->prev = b->prev;
  pthread_mutex_unlock(&fsh_blocks_lock);
  p = b;
#elif defined(FSH_HEAP_PROFILE)
  fsh_hblock *h = (fsh_hblock *)p - 1;
  int64_t freed_bytes = h->size;
  if (h->stack != 0) fsh_heap_free(h);
  p = h;
#elif defined(FSH_CHECK_OWNERSHIP)
  fsh_check_live(p, "a value was dropped twice");
  fsh_oblock *o = (fsh_oblock *)p - 1;
  int64_t freed_bytes = o->size;
  o->state = FSH_DEAD;
  p = o;
#else
  int64_t freed_bytes = fsh_alloc_budget_now ? fsh_block_bytes(p) : 0;
#endif
  if (fsh_alloc_budget_now && !fsh_in_alloc_budget_panic && freed_bytes > 0)
    fsh_alloc_budget_uncharge(freed_bytes);
  if (counted && fsh_stats_on()) __atomic_sub_fetch(&fsh_heap_bytes, fsh_block_bytes(p), __ATOMIC_RELAXED);
#ifdef FSH_CHECK_OWNERSHIP
  p = fsh_quarantined(o);
  if (!p) return;
#endif
  fsh_free(p);
}

// What drops the program's top-level consts at exit, which the leak check runs first, unless tasks
// were left running, which may still read them.
static void (*fsh_constants_drop)(void) = NULL;

void fsh_rt_constants(void (*drop)(void)) {
  fsh_constants_drop = drop;
}

// The consts whose drop runs the program's code, linked as each is made, so the newest is dropped
// first, as a scope's values are. One computed while compiling is linked before main, and again where
// start-up code gets to its declaration, which moves it there.
typedef struct fsh_made { struct fsh_made *before; void (*drop)(void); } fsh_made;
static pthread_mutex_t fsh_made_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_made *fsh_made_last = NULL;
// Those whose drop has run, and whether one since the last look emptied an array, a Map or a union.
static fsh_made *fsh_made_dropped = NULL;
static int32_t fsh_emptied = 0, fsh_emptied_rounds = 0;

static void fsh_unlink_made(fsh_made **at, fsh_made *made) {
  for (; *at; at = &(*at)->before) if (*at == made) {
    *at = made->before;
    return;
  }
}

void fsh_rt_made(fsh_made *made) {
  pthread_mutex_lock(&fsh_made_lock);
  fsh_unlink_made(&fsh_made_last, made);
  fsh_unlink_made(&fsh_made_dropped, made);
  made->before = fsh_made_last;
  fsh_made_last = made;
  pthread_mutex_unlock(&fsh_made_lock);
}

// Called as a const's drop is to empty a part of it, giving whether it may. Disposers that add another
// each time would keep the program from ending, so after 100 rounds what is left goes with the process.
int32_t fsh_rt_emptied(void) {
  fsh_emptied = 1;
  if (fsh_emptied_rounds >= 100) fsh_abandoned = 1;
  return !fsh_abandoned;
}

// A const one of these drops reads for the first time is made then, and dropped next. Where one was
// emptied, a disposer may have added to it or to another, so each is looked at again.
static void fsh_drop_made(void) {
  while (!fsh_abandoned) {
    pthread_mutex_lock(&fsh_made_lock);
    if (!fsh_made_last && fsh_emptied) {
      fsh_emptied = 0;
      fsh_emptied_rounds++;
      while (fsh_made_dropped) {
        fsh_made *again = fsh_made_dropped;
        fsh_made_dropped = again->before;
        again->before = fsh_made_last;
        fsh_made_last = again;
      }
    }
    fsh_made *made = fsh_made_last;
    if (made) {
      fsh_made_last = made->before;
      made->before = fsh_made_dropped;
      fsh_made_dropped = made;
    }
    pthread_mutex_unlock(&fsh_made_lock);
    if (!made) return;
    made->drop();
  }
}

static int32_t fsh_me(void);
static int fsh_mine(int32_t holder);
static int fsh_poison_holder(int32_t holder);
static int fsh_halted(int32_t *word, int32_t holder);
static void fsh_exit_give_up(void);

// How many lazy consts this thread is making. Not counted as locks held, under which JS can't be
// called, as making a const may.
static _Thread_local int32_t fsh_making = 0;

// The threads waiting for a lazy const or Lock another holds, and which word.
// When neg is 1, the word is a lazy const's state (holder is -*word); when 0, a Lock's word.
typedef struct fsh_awaited { struct fsh_awaited *next; int32_t by; int32_t *word; int32_t neg; } fsh_awaited;
static pthread_mutex_t fsh_awaited_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_awaited *fsh_awaited_first = NULL;

// Joins those waiting, unless the current holder of mine->word waits, itself or through others,
// for a const or Lock this thread holds, so no wait here would end. Reading mine->word under
// fsh_awaited_lock avoids acting on a stale holder that already released the word before waiting.
// Returns 1 when linked, 0 on a cycle, or 2 when mine->word is no longer held by a thread.
static int fsh_await(fsh_awaited *mine) {
  int ring = 0;
  pthread_mutex_lock(&fsh_awaited_lock);
  int32_t first = __atomic_load_n(mine->word, __ATOMIC_ACQUIRE);
  int32_t holder = mine->neg ? -first : first;
  if (holder <= 0) {
    pthread_mutex_unlock(&fsh_awaited_lock);
    return 2;
  }
  if (fsh_mine(holder)) {
    pthread_mutex_unlock(&fsh_awaited_lock);
    return 0;
  }
  int steps = 0;
  for (fsh_awaited *w = fsh_awaited_first; w && !ring && steps < 256;) {
    if (w->by != holder) {
      w = w->next;
      continue;
    }
    int32_t raw = __atomic_load_n(w->word, __ATOMIC_ACQUIRE);
    holder = w->neg ? -raw : raw;
    if (holder <= 0) break;
    ring = fsh_mine(holder);
    steps++;
    w = fsh_awaited_first;
  }
  if (!ring) {
    mine->next = fsh_awaited_first;
    fsh_awaited_first = mine;
  }
  pthread_mutex_unlock(&fsh_awaited_lock);
  return !ring;
}

static void fsh_unawait(fsh_awaited *mine) {
  pthread_mutex_lock(&fsh_awaited_lock);
  fsh_awaited **at = &fsh_awaited_first;
  while (*at && *at != mine) at = &(*at)->next;
  if (*at == mine) *at = mine->next;
  pthread_mutex_unlock(&fsh_awaited_lock);
}

// A lazy const's state: 0 unmade, minus the token of the thread making it, 2 ready, 3 dropped. The
// thread that moves it from 0 makes the value (1) and publishes it with end; any other waits until it
// is ready (0). 2 when it never will be: the program's end dropped it, making it panicked, or this
// thread is making it, or would wait for one that waits for this. Making it takes once per program,
// so a waiter yields rather than parks.
int32_t fsh_rt_once_begin(int32_t *state) {
  int32_t seen = 0;
  if (__atomic_compare_exchange_n(state, &seen, -fsh_me(), 0, __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE)) {
    fsh_making++;
    return 1;
  }
  fsh_awaited mine = { NULL, fsh_me(), state, 1 };
  int waits = 0, never = 0;
  while (!never && (seen = __atomic_load_n(state, __ATOMIC_ACQUIRE)) < 2) {
    if (fsh_mine(-seen) || fsh_poison_holder(-seen)) never = 1;
    else if (fsh_halted(state, -seen)) fsh_exit_give_up();
    else if (waits) sched_yield();
    else {
      int awaited = fsh_await(&mine);
      if (awaited == 0) never = 1;
      else if (awaited == 1) waits = 1;
    }
  }
  if (waits) fsh_unawait(&mine);
  return never || seen == 3 ? 2 : 0;
}

void fsh_rt_once_end(int32_t *state) {
  if (fsh_making > 0) fsh_making--;
  __atomic_store_n(state, 2, __ATOMIC_RELEASE);
}

// blackBox's barrier: as far as the optimizer knows, the value at `at` is read and may be changed
// here. The empty asm keeps that true even where link-time optimization inlines the call.
void fsh_rt_black_box(void *at) {
  __asm__ volatile("" : : "r"(at) : "memory");
}

// What tears the JS engine down, when the program has one, so what JS still holds, like Fish
// callbacks, is freed before the leak check counts it; after a panic, values it left held keep
// the engine from being torn down. Only a panic that ends the program counts: one a spawned task
// isolated has dropped what it held.
static void (*fsh_engine_end)(void) = NULL;
static int32_t fsh_panic_began = 0;
// What frees the list of tasks that waited on the shutdown signal, when the program asked for it:
// the signal itself lives to the end, so nothing else frees it.
static void (*fsh_shutdown_end)(void) = NULL;
// What drops the process.on("exit") listeners still held when the program ends without running
// them, as a panic does, when the program registered any.
static void (*fsh_exit_hooks_end)(void) = NULL;

#ifdef FSH_LEAK_SITES
static void fsh_leak_report(void);
#endif
#ifdef FSH_COPY_SITES
static void fsh_copy_report(void);
#endif

__attribute__((destructor)) static void fsh_leaks(void) {
  const char *allocs = getenv("FISH_ALLOCS");
  if (allocs && allocs[0] == '1') fprintf(stderr, "fish: allocated %lld\n", (long long)(__atomic_load_n(&fsh_allocated, __ATOMIC_RELAXED) - fsh_allocated_before_main));
  __atomic_store_n(&fsh_stopping, 1, __ATOMIC_SEQ_CST);
  if (__atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0 || __atomic_load_n(&fsh_shutdown_busy, __ATOMIC_SEQ_CST) != 0) fsh_abandoned = 1;
  if (!fsh_abandoned) fsh_drop_made();
  if (fsh_constants_drop && !fsh_abandoned) fsh_constants_drop();
  if (fsh_shutdown_end && !fsh_abandoned) fsh_shutdown_end();
  if (fsh_exit_hooks_end && !fsh_abandoned) fsh_exit_hooks_end();
  // A program that never allocated never asked, and has nothing to report.
  int32_t check = __atomic_load_n(&fsh_counting, __ATOMIC_RELAXED) > 0;
  if (check && fsh_engine_end && !fsh_abandoned && !fsh_panic_began) fsh_engine_end();
  int64_t live = __atomic_load_n(&fsh_live, __ATOMIC_RELAXED);
  // After a panic, what JS frames it unwound held is still live in the engine, not leaked.
  int32_t held = fsh_engine_end && fsh_panic_began;
#ifdef FSH_LEAK_SITES
  if (live != 0 && !fsh_abandoned && !held) fsh_leak_report();
#else
  if (check && live != 0 && !fsh_abandoned && !held) fprintf(stderr, "fish: leaked %lld allocations\n", (long long)live);
#endif
#ifdef FSH_COPY_SITES
  fsh_copy_report();
#endif
  if (fsh_test_checks && !fsh_abandoned && !fsh_panic_began) fsh_left_report();
}

typedef struct fsh_str {
  int64_t count;
  int64_t length;
  const char *bytes;
  struct fsh_str *base;
  int64_t units;
  int64_t *crumbs;
  // The bytes own has room for; a slice's is 0.
  int64_t capacity;
  char own[];
} fsh_str;

// A string of FSH_SMALL bytes or fewer is held in its pointer word, with no block and no count:
// the low bit set, its length in bits 1 to 3, and its bytes in the word's upper seven bytes,
// unused ones zero, so two small strings are equal exactly when their words are. A block is at
// least 8-byte aligned, so its address never has the low bit set. Code reading a string's fields
// opens it first: a small string is copied into a block on the caller's stack, a view, which
// counts as a literal and lives as long as the caller's frame, so nothing may keep it. A 32-bit
// pointer, as wasm32's is, has room for three bytes.
#define FSH_SMALL ((int)sizeof(void *) - 1)

static inline int fsh_small(const fsh_str *s) {
  return ((uintptr_t)s & 1) != 0;
}

static fsh_str *fsh_small_of(const char *bytes, int64_t length) {
  uint64_t w = 1 | (uint64_t)length << 1;
  for (int64_t i = 0; i < length; i++) w |= (uint64_t)(unsigned char)bytes[i] << (8 * (i + 1));
  return (fsh_str *)(uintptr_t)w;
}

typedef struct {
  char own[8];
  fsh_str s;
} fsh_view;

static fsh_str *fsh_open(fsh_str *s, fsh_view *v) {
  if (!fsh_small(s)) {
    // A literal's count is -1, and it has no block.
    if (s && s->count >= 0) FSH_OWNED(s, "a string was read through a borrow after it was dropped");
    return s;
  }
  uint64_t w = (uint64_t)(uintptr_t)s;
  int64_t n = (int64_t)(w >> 1 & 7);
  for (int64_t i = 0; i < 8; i++) v->own[i] = i < n ? (char)(w >> (8 * (i + 1))) : 0;
  v->s.count = -1;
  v->s.length = n;
  v->s.bytes = v->own;
  v->s.base = NULL;
  v->s.units = -1;
  v->s.crumbs = NULL;
  v->s.capacity = 0;
  return &v->s;
}

// Rebinds s to a string whose fields can be read, for the rest of the enclosing block.
#define FSH_OPEN(s) fsh_view s##_view; s = fsh_open(s, &s##_view)

static inline int64_t fsh_len(const fsh_str *s) {
  return fsh_small(s) ? (int64_t)((uintptr_t)s >> 1 & 7) : s->length;
}

// A string's UTF-16 length when it is known without counting, or -1.
static int64_t fsh_known_units(fsh_str *s);

// A string may be shared between tasks on different threads, so its count changes atomically.
void fsh_rt_str_retain(fsh_str *s) {
  if (!s || fsh_small(s) || __atomic_load_n(&s->count, __ATOMIC_RELAXED) < 0) return;
  FSH_OWNED(s, "a string was copied through a borrow after it was dropped");
  __atomic_fetch_add(&s->count, 1, __ATOMIC_RELAXED);
}

void fsh_rt_str_release(fsh_str *s) {
  if (!s || fsh_small(s) || __atomic_load_n(&s->count, __ATOMIC_RELAXED) < 0) return;
  FSH_OWNED(s, "a string was dropped twice");
  if (__atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_rt_str_release(s->base);
  fsh_rt_free(s->crumbs);
  fsh_rt_free(s);
}

_Noreturn void fsh_rt_panic(const char *message);

// States for the static analyzer what the code guarantees but it can't follow; nothing in a build.
#ifdef __clang_analyzer__
#define FSH_ASSUME(c) do { if (!(c)) __builtin_unreachable(); } while (0)
#else
#define FSH_ASSUME(c) ((void)0)
#endif

// Marks a statement whose analyzer report is known and meant, where no assumption answers it.
#if defined(__clang_analyzer__) && __has_attribute(suppress)
#define FSH_ANALYZER_MEANT __attribute__((suppress))
#else
#define FSH_ANALYZER_MEANT
#endif

