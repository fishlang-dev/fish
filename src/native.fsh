import { CASEMAP } from "./casemap.fsh";
import { UNICODE_TABLES } from "./unicode.fsh";

// The C half of the runtime, compiled by the same clang call as a program's IR. Its entry
// points are named `fsh_rt_*`.

// Every allocation goes through fsh_rt_alloc and fsh_rt_free. With FISH_LEAKS=1 in the
// environment they count what is live, and a program reports at exit how many blocks it never
// freed; a --leaks build always reports them, grouped by where each was allocated.
//
// A string is a block: a reference count, its length in bytes, a pointer to its bytes, the
// block it shares them with when it is a slice, its UTF-16 length once known (-1 before), its
// breadcrumbs once built, then any bytes it holds itself. A count below zero marks a literal,
// which lives for the whole program, so retain and release skip it.

// A float is written as JavaScript's `String(x)` writes a number: the fewest digits that read
// back as the same value, in plain notation for exponents from -7 to 20 and in exponent
// notation otherwise. An f32 takes the fewest digits that read back as the same f32.
export const NATIVE = String.raw`
#ifdef __linux__
// For sched_getaffinity's CPU sets.
#define _GNU_SOURCE
#endif
#include <math.h>
#include <stdio.h>
#include <stdarg.h>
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
    text = malloc((size_t)n + 1);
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
static int kill(int pid, int sig) { return fsh_win_unsupported(); }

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
      char *child = malloc(n);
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
static inline int kill(pid_t pid, int sig) { errno = ENOSYS; return -1; }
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
static inline int socket(int domain, int type, int protocol) { errno = ENOSYS; return -1; }
static inline int bind(int fd, const struct sockaddr *at, socklen_t n) { errno = ENOSYS; return -1; }
static inline int listen(int fd, int backlog) { errno = ENOSYS; return -1; }
static inline int connect(int fd, const struct sockaddr *at, socklen_t n) { errno = ENOSYS; return -1; }
static inline int setsockopt(int fd, int level, int name, const void *value, socklen_t n) { errno = ENOSYS; return -1; }
static inline int getsockname(int fd, struct sockaddr *at, socklen_t *n) { errno = ENOSYS; return -1; }
static inline int getpeername(int fd, struct sockaddr *at, socklen_t *n) { errno = ENOSYS; return -1; }
static inline ssize_t sendto(int fd, const void *data, size_t n, int flags, const struct sockaddr *to, socklen_t len) { errno = ENOSYS; return -1; }
static inline ssize_t recvfrom(int fd, void *data, size_t n, int flags, struct sockaddr *from, socklen_t *len) { errno = ENOSYS; return -1; }
struct sockaddr_un { sa_family_t sun_family; char sun_path[108]; };
#else
#include <netdb.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#endif

// Tasks run on several threads, so everything they share is counted atomically.
static int64_t fsh_live = 0;
// Whether blocks are counted, -1 until the first allocation asks. Only a leak report reads the
// count, and one counter every thread writes at each allocation and free slows a server down, so
// a program not asked for its leaks counts nothing. A top-level const's constructor may allocate
// before any of this file's run, which is why the first allocation reads the environment.
#ifdef FSH_LEAK_SITES
static int32_t fsh_counting = 1;
#else
static int32_t fsh_counting = -1;
#endif

static int32_t fsh_counts(void) {
  int32_t counting = __atomic_load_n(&fsh_counting, __ATOMIC_RELAXED);
  if (counting < 0) {
    const char *check = getenv("FISH_LEAKS");
    counting = check && check[0] == '1';
    __atomic_store_n(&fsh_counting, counting, __ATOMIC_RELAXED);
  }
  return counting;
}
// Set when the program ends with tasks still running, whose memory is never freed.
static int32_t fsh_abandoned = 0;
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

#ifdef FSH_LEAK_SITES
// A --leaks build's blocks each start with a header naming the allocation's site, on one list
// the report walks at exit. Its size keeps the block after it 16-byte aligned, as malloc's is.
typedef struct fsh_block { const char *site; const char *name; int64_t size; struct fsh_block *prev, *next; int64_t pad; } fsh_block;
static fsh_block fsh_blocks = { NULL, NULL, 0, &fsh_blocks, &fsh_blocks, 0 };
static pthread_mutex_t fsh_blocks_lock = PTHREAD_MUTEX_INITIALIZER;
static void fsh_site(fsh_block *b);
#endif

// A request's budget under serve's limits: what its tasks have allocated, how many tasks it has
// spawned (its handler's own included), and the CPU its tasks' polls took, against the limits
// given, 0 for none. The task running when it is entered, and every task spawned from one holding
// it, holds a count on it. Going over is noted where it happens, an allocation or a spawn, and
// acted on when the poll it happened in ends, where no lock is held: the request's signal aborts.
typedef struct fsh_budget {
  int64_t refs;
  int64_t bytes, tasks, cpu_ns;
  int64_t max_bytes, max_tasks, max_cpu_ns;
  // Which limit went first: 1 bytes, 2 tasks, 3 CPU; and whether the signal was aborted for it.
  int32_t over, aborted;
  struct fsh_signal *signal;
} fsh_budget;
static _Thread_local fsh_budget *fsh_budget_now = NULL;

static void fsh_budget_over(fsh_budget *b, int32_t which) {
  int32_t none = 0;
  __atomic_compare_exchange_n(&b->over, &none, which, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

static void fsh_budget_charge(fsh_budget *b, int64_t size) {
  if (__atomic_add_fetch(&b->bytes, size, __ATOMIC_RELAXED) > b->max_bytes && b->max_bytes > 0) fsh_budget_over(b, 1);
}

void *fsh_rt_alloc(int64_t size) {
#ifdef FSH_LEAK_SITES
  // A size the header would overflow fails as one malloc can't give.
  fsh_block *b = size < 0 || size > INT64_MAX - (int64_t)sizeof(fsh_block) ? NULL : malloc(sizeof(fsh_block) + size);
  void *p = b ? b + 1 : NULL;
#elif defined(FSH_HEAP_PROFILE)
  fsh_hblock *h = size < 0 || size > INT64_MAX - (int64_t)sizeof(fsh_hblock) ? NULL : malloc(sizeof(fsh_hblock) + size);
  void *p = h ? h + 1 : NULL;
  if (h) {
    h->size = size;
    fsh_heap_alloc(h);
  }
#else
  void *p = malloc(size);
#endif
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  if (fsh_counts()) __atomic_fetch_add(&fsh_live, 1, __ATOMIC_RELAXED);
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
  if (fsh_counts()) __atomic_fetch_sub(&fsh_live, 1, __ATOMIC_RELAXED);
#ifdef FSH_LEAK_SITES
  fsh_block *b = (fsh_block *)p - 1;
  pthread_mutex_lock(&fsh_blocks_lock);
  b->prev->next = b->next;
  b->next->prev = b->prev;
  pthread_mutex_unlock(&fsh_blocks_lock);
  p = b;
#elif defined(FSH_HEAP_PROFILE)
  fsh_hblock *h = (fsh_hblock *)p - 1;
  if (h->stack != 0) fsh_heap_free(h);
  p = h;
#endif
  free(p);
}

// What drops the program's top-level consts at exit, which the leak check runs first, unless tasks
// were left running, which may still read them.
static void (*fsh_constants_drop)(void) = NULL;

void fsh_rt_constants(void (*drop)(void)) {
  fsh_constants_drop = drop;
}

// A lazy const's state: 0 unmade, 1 being made, 2 ready. The thread that moves it from 0 to 1 makes
// the value (begin gives 1) and publishes it with end; any other waits until it is ready (begin
// gives 0). Making it takes once per program, so a waiter yields rather than parks.
_Bool fsh_rt_once_begin(int32_t *state) {
  int32_t unmade = 0;
  if (__atomic_compare_exchange_n(state, &unmade, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE)) return 1;
  while (__atomic_load_n(state, __ATOMIC_ACQUIRE) != 2) sched_yield();
  return 0;
}

void fsh_rt_once_end(int32_t *state) {
  __atomic_store_n(state, 2, __ATOMIC_RELEASE);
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

#ifdef FSH_LEAK_SITES
static void fsh_leak_report(void);
#endif

__attribute__((destructor)) static void fsh_leaks(void) {
  __atomic_store_n(&fsh_stopping, 1, __ATOMIC_SEQ_CST);
  if (__atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0 || __atomic_load_n(&fsh_shutdown_busy, __ATOMIC_SEQ_CST) != 0) fsh_abandoned = 1;
  if (fsh_constants_drop && !fsh_abandoned) fsh_constants_drop();
  if (fsh_shutdown_end && !fsh_abandoned) fsh_shutdown_end();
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
}

typedef struct fsh_str {
  int64_t count;
  int64_t length;
  const char *bytes;
  struct fsh_str *base;
  int64_t units;
  int64_t *crumbs;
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
  if (!fsh_small(s)) return s;
  uint64_t w = (uint64_t)(uintptr_t)s;
  int64_t n = (int64_t)(w >> 1 & 7);
  for (int64_t i = 0; i < 8; i++) v->own[i] = i < n ? (char)(w >> (8 * (i + 1))) : 0;
  v->s.count = -1;
  v->s.length = n;
  v->s.bytes = v->own;
  v->s.base = NULL;
  v->s.units = -1;
  v->s.crumbs = NULL;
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
  if (s && !fsh_small(s) && __atomic_load_n(&s->count, __ATOMIC_RELAXED) >= 0) __atomic_fetch_add(&s->count, 1, __ATOMIC_RELAXED);
}

void fsh_rt_str_release(fsh_str *s) {
  if (!s || fsh_small(s) || __atomic_load_n(&s->count, __ATOMIC_RELAXED) < 0 || __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_rt_str_release(s->base);
  fsh_rt_free(s->crumbs);
  fsh_rt_free(s);
}

void fsh_rt_panic(const char *message);

// A new block holding room for length bytes of its own, its UTF-16 length not yet known. Code
// that fills it may leave a short string in a block; fsh_str_done makes that small.
static fsh_str *fsh_str_new(int64_t length) {
  int64_t size;
  if (length < 0 || __builtin_add_overflow(length, (int64_t)sizeof(fsh_str), &size)) fsh_rt_panic("capacity overflow\n");
  fsh_str *s = fsh_rt_alloc(size);
  s->count = 1;
  s->length = length;
  s->bytes = s->own;
  s->base = NULL;
  s->units = -1;
  s->crumbs = NULL;
  return s;
}

static fsh_str *fsh_str_of(const char *bytes, int64_t length) {
  if (length <= FSH_SMALL) return fsh_small_of(bytes, length);
  fsh_str *s = fsh_str_new(length);
  memcpy(s->own, bytes, length);
  return s;
}

// A block just filled, made small when it is short enough.
static fsh_str *fsh_str_done(fsh_str *s) {
  if (s->length > FSH_SMALL) return s;
  fsh_str *small = fsh_small_of(s->bytes, s->length);
  fsh_rt_free(s);
  return small;
}

// Text is WTF-8: UTF-8, plus a lone surrogate in its 3-byte form, as JavaScript strings may
// hold one. A surrogate's 3-byte form starts ED A0 to ED BF; a high one ED A0 to ED AF.
static int fsh_high_at(const unsigned char *p) { return p[0] == 0xED && p[1] >= 0xA0 && p[1] <= 0xAF; }
static int fsh_low_at(const unsigned char *p) { return p[0] == 0xED && p[1] >= 0xB0 && p[1] <= 0xBF; }
static uint32_t fsh_three(const unsigned char *p) { return (p[0] & 0x0F) << 12 | (p[1] & 0x3F) << 6 | (p[2] & 0x3F); }

// The code point at byte at in s, as a new string, moving at past it; NULL past the end. A
// lone surrogate's 3-byte form is a code point of its own, as JavaScript's iterator gives one.
fsh_str *fsh_rt_str_next(fsh_str *s, int64_t *at) {
  FSH_OPEN(s);
  if (*at >= s->length) return NULL;
  const unsigned char *p = (const unsigned char *)s->bytes + *at;
  int64_t n = p[0] < 0x80 ? 1 : p[0] < 0xE0 ? 2 : p[0] < 0xF0 ? 3 : 4;
  if (*at + n > s->length) n = s->length - *at;
  *at += n;
  return fsh_str_of((const char *)p, n);
}

// Joins strings. Where a lone high surrogate meets a lone low one, the two become the pair's
// 4-byte form, as joining them in JavaScript makes one character.
fsh_str *fsh_rt_str_join(fsh_str **parts, int64_t n) {
  int64_t length = 0, units = 0;
  for (int64_t i = 0; i < n; i++) {
    if (__builtin_add_overflow(length, fsh_len(parts[i]), &length)) fsh_rt_panic("capacity overflow\n");
    int64_t known = fsh_known_units(parts[i]);
    units = units < 0 || known < 0 ? -1 : units + known;
  }
  // Joining only ever shortens at a pair, so a short total is built on the stack.
  char small[FSH_SMALL + 1];
  fsh_str *s = length <= FSH_SMALL ? NULL : fsh_str_new(length);
  unsigned char *own = s ? (unsigned char *)s->own : (unsigned char *)small;
  unsigned char *at = own;
  for (int64_t i = 0; i < n; i++) {
    fsh_str *part = parts[i];
    FSH_OPEN(part);
    const unsigned char *from = (const unsigned char *)part->bytes;
    int64_t size = part->length;
    if (size >= 3 && at - own >= 3 && fsh_high_at(at - 3) && fsh_low_at(from)) {
      uint32_t code = 0x10000 + ((fsh_three(at - 3) - 0xD800) << 10) + (fsh_three(from) - 0xDC00);
      at -= 3;
      *at++ = 0xF0 | code >> 18;
      *at++ = 0x80 | (code >> 12 & 0x3F);
      *at++ = 0x80 | (code >> 6 & 0x3F);
      *at++ = 0x80 | (code & 0x3F);
      from += 3;
      size -= 3;
    }
    memcpy(at, from, size);
    at += size;
  }
  if (!s) return fsh_small_of(small, at - own);
  s->length = at - own;
  s->units = units;
  return fsh_str_done(s);
}

fsh_str *fsh_rt_str_concat(fsh_str *a, fsh_str *b) {
  fsh_str *parts[2] = { a, b };
  return fsh_rt_str_join(parts, 2);
}

// The pieces of an array's join, gathered so they are joined once, in time linear in the result.
typedef struct { fsh_str **parts; int64_t count, capacity; } fsh_joining;

void *fsh_rt_join_start(void) {
  return calloc(1, sizeof(fsh_joining));
}

void fsh_rt_join_push(fsh_joining *j, fsh_str *s) {
  if (j->count == j->capacity) {
    j->capacity = j->capacity > 0 ? j->capacity * 2 : 8;
    j->parts = realloc(j->parts, (size_t)j->capacity * sizeof(fsh_str *));
  }
  fsh_rt_str_retain(s);
  j->parts[j->count++] = s;
}

fsh_str *fsh_rt_join_end(fsh_joining *j) {
  fsh_str *s = fsh_rt_str_join(j->parts, j->count);
  for (int64_t i = 0; i < j->count; i++) fsh_rt_str_release(j->parts[i]);
  free(j->parts);
  free(j);
  return s;
}

// The UTF-16 unit at byte *at, moving past it. A 4-byte character is two units: its high
// surrogate, leaving *at on the character with *half set, then its low one.
static uint32_t fsh_next(const unsigned char *s, int64_t *at, int *half) {
  const unsigned char *p = s + *at;
  uint32_t c = p[0];
  if (c < 0x80) { *at += 1; return c; }
  if (c < 0xE0) { *at += 2; return (c & 0x1F) << 6 | (p[1] & 0x3F); }
  if (c < 0xF0) { *at += 3; return fsh_three(p); }
  uint32_t code = (c & 0x07) << 18 | (p[1] & 0x3F) << 12 | (p[2] & 0x3F) << 6 | (p[3] & 0x3F);
  if (!*half) { *half = 1; return 0xD800 + ((code - 0x10000) >> 10); }
  *half = 0;
  *at += 4;
  return 0xDC00 + ((code - 0x10000) & 0x3FF);
}

// The UTF-16 length, counted once and kept; a small string's is counted each time.
int64_t fsh_rt_str_units(fsh_str *s) {
  // A small string of ASCII bytes, the usual one, has a unit per byte.
  if (fsh_small(s) && ((uint64_t)(uintptr_t)s & 0x8080808080808000ull) == 0) return fsh_len(s);
  FSH_OPEN(s);
  int64_t known = __atomic_load_n(&s->units, __ATOMIC_ACQUIRE);
  if (known >= 0) return known;
  int64_t at = 0, n = 0;
  int half = 0;
  while (at < s->length) {
    fsh_next((const unsigned char *)s->bytes, &at, &half);
    n++;
  }
  __atomic_store_n(&s->units, n, __ATOMIC_RELEASE);
  return n;
}

static int64_t fsh_known_units(fsh_str *s) {
  return fsh_small(s) ? fsh_rt_str_units(s) : __atomic_load_n(&s->units, __ATOMIC_ACQUIRE);
}

// Breadcrumbs: where every 64th UTF-16 unit is, as its character's byte offset times two, plus
// one when the unit is a pair's second half. A literal's are made by the compiler.
#define FSH_STRIDE 64

// Two threads may build them at once; the first to finish installs its own, and the other
// frees what it built.
static void fsh_crumbs(fsh_str *s, int64_t units) {
  int64_t *crumbs = fsh_rt_alloc((units / FSH_STRIDE + 1) * sizeof(int64_t));
  int64_t at = 0;
  int half = 0;
  for (int64_t unit = 0; unit < units; unit++) {
    if (unit % FSH_STRIDE == 0) crumbs[unit / FSH_STRIDE] = at * 2 + half;
    fsh_next((const unsigned char *)s->bytes, &at, &half);
  }
  int64_t *none = NULL;
  if (!__atomic_compare_exchange_n(&s->crumbs, &none, crumbs, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) fsh_rt_free(crumbs);
}

// Where UTF-16 unit i is: the byte its character starts at, and whether it is the second half
// of a pair. All-ASCII text is indexed directly; other text walks on from the breadcrumb at
// or before i, at most 63 units.
static int64_t fsh_seek(fsh_str *s, int64_t i, int *half) {
  FSH_OPEN(s);
  *half = 0;
  int64_t units = fsh_rt_str_units(s);
  if (units == s->length) return i;
  if (i >= units) return s->length;
  int64_t at = 0, unit = 0;
  int64_t *crumbs = __atomic_load_n(&s->crumbs, __ATOMIC_ACQUIRE);
  if (!crumbs && __atomic_load_n(&s->count, __ATOMIC_RELAXED) >= 0 && units > FSH_STRIDE) {
    fsh_crumbs(s, units);
    crumbs = __atomic_load_n(&s->crumbs, __ATOMIC_ACQUIRE);
  }
  if (crumbs) {
    int64_t crumb = crumbs[i / FSH_STRIDE];
    at = crumb / 2;
    *half = crumb % 2;
    unit = i / FSH_STRIDE * FSH_STRIDE;
  }
  for (; unit < i; unit++) fsh_next((const unsigned char *)s->bytes, &at, half);
  return at;
}

uint16_t fsh_rt_str_unit(fsh_str *s, int64_t i) {
  FSH_OPEN(s);
  int half;
  int64_t at = fsh_seek(s, i, &half);
  return fsh_next((const unsigned char *)s->bytes, &at, &half);
}

// The one-unit string at UTF-16 unit i: a character's own bytes, or for half of a pair, that
// lone surrogate, as JavaScript gives.
fsh_str *fsh_rt_str_at(fsh_str *s, int64_t i) {
  uint32_t u = fsh_rt_str_unit(s, i);
  char bytes[3];
  int n = 0;
  if (u < 0x80) bytes[n++] = u;
  else if (u < 0x800) {
    bytes[n++] = 0xC0 | u >> 6;
    bytes[n++] = 0x80 | (u & 0x3F);
  } else {
    bytes[n++] = 0xE0 | u >> 12;
    bytes[n++] = 0x80 | (u >> 6 & 0x3F);
    bytes[n++] = 0x80 | (u & 0x3F);
  }
  return fsh_str_of(bytes, n);
}

// s.at(i): the one-unit string, a negative i counting from the end, or NULL past either end.
fsh_str *fsh_rt_str_at_or_null(fsh_str *s, int64_t i) {
  int64_t n = fsh_rt_str_units(s);
  if (i < 0) i += n;
  return i < 0 || i >= n ? NULL : fsh_rt_str_at(s, i);
}

// s.charAt(i): the one-unit string, or an empty one out of range.
fsh_str *fsh_rt_str_char_at(fsh_str *s, int64_t i) {
  if (i < 0 || i >= fsh_rt_str_units(s)) return fsh_str_of("", 0);
  return fsh_rt_str_at(s, i);
}

// s.codePointAt(i): the code point a pair starting at i makes, or the unit there, or -1 past
// the end.
int64_t fsh_rt_str_code_point_at(fsh_str *s, int64_t i) {
  int64_t n = fsh_rt_str_units(s);
  if (i < 0 || i >= n) return -1;
  uint16_t high = fsh_rt_str_unit(s, i);
  if (high < 0xD800 || high > 0xDBFF || i + 1 >= n) return high;
  uint16_t low = fsh_rt_str_unit(s, i + 1);
  if (low < 0xDC00 || low > 0xDFFF) return high;
  return 0x10000 + ((int64_t)(high - 0xD800) << 10) + (low - 0xDC00);
}

// Searching. A search with no lone surrogate matches whole characters, so it compares bytes;
// one holding a lone surrogate may match half of a pair, so it compares UTF-16 units.
static int fsh_has_lone(fsh_str *s) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  for (int64_t i = 0; i + 1 < s->length; i++) if (p[i] == 0xED && p[i + 1] >= 0xA0) return 1;
  return 0;
}

// The UTF-16 units of s, in a buffer the caller frees.
static uint16_t *fsh_utf16(fsh_str *s) {
  FSH_OPEN(s);
  uint16_t *units = fsh_rt_alloc((fsh_rt_str_units(s) + 1) * sizeof(uint16_t));
  int64_t at = 0, n = 0;
  int half = 0;
  while (at < s->length) units[n++] = fsh_next((const unsigned char *)s->bytes, &at, &half);
  return units;
}

static int64_t fsh_clamp(int64_t i, int64_t n) {
  return i < 0 ? 0 : i > n ? n : i;
}

// Where needle first occurs in s at or after unit from, by units, or -1.
static int64_t fsh_find_units(fsh_str *s, fsh_str *needle, int64_t from) {
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle), found = -1;
  uint16_t *a = fsh_utf16(s), *b = fsh_utf16(needle);
  for (int64_t i = from; found < 0 && i + m <= n; i++) {
    if (memcmp(a + i, b, m * sizeof(uint16_t)) == 0) found = i;
  }
  fsh_rt_free(a);
  fsh_rt_free(b);
  return found;
}

// The byte where whole characters start at or after unit i: past a pair whose second half i is.
static int64_t fsh_start_at(fsh_str *s, int64_t i) {
  int half;
  int64_t at = fsh_seek(s, i, &half);
  return half ? at + 4 : at;
}

// A match's unit is counted from where the search started, whose unit is known, so repeated
// searches along a string take linear time.
int64_t fsh_rt_str_index_of(fsh_str *s, fsh_str *needle, int64_t from) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s);
  from = fsh_clamp(from, n);
  if (needle->length == 0) return from;
  if (fsh_has_lone(needle)) return fsh_find_units(s, needle, from);
  int half;
  int64_t start = fsh_seek(s, from, &half);
  int64_t unit = from;
  if (half) {
    start += 4;
    unit++;
  }
  for (int64_t at = start; at + needle->length <= s->length; at++) {
    const char *first = memchr(s->bytes + at, needle->bytes[0], s->length - needle->length + 1 - at);
    if (!first) break;
    at = first - s->bytes;
    if (memcmp(s->bytes + at, needle->bytes, needle->length) != 0) continue;
    if (n == s->length) return at;
    int h = 0;
    for (int64_t i = start; i < at; unit++) fsh_next((const unsigned char *)s->bytes, &i, &h);
    return unit;
  }
  return -1;
}

// Where needle last occurs in s starting at or before unit from, by units, or -1.
int64_t fsh_rt_str_last_index_of(fsh_str *s, fsh_str *needle, int64_t from) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle);
  from = fsh_clamp(from, n);
  if (m > n) return -1;
  if (from > n - m) from = n - m;
  // By bytes, back from where unit from is, at each character's start; the unit a match is at
  // is its byte offset when every character is one byte, else counted up to it.
  if (needle->length == 0) return from;
  if (!fsh_has_lone(needle)) {
    int half;
    int64_t start = fsh_seek(s, from, &half);
    for (int64_t at = start; at >= 0; at--) {
      if ((((const unsigned char *)s->bytes)[at] & 0xc0) == 0x80) continue;
      if (at + needle->length > s->length || memcmp(s->bytes + at, needle->bytes, needle->length) != 0) continue;
      if (n == s->length) return at;
      int64_t unit = 0, i = 0;
      int h = 0;
      while (i < at) {
        fsh_next((const unsigned char *)s->bytes, &i, &h);
        unit++;
      }
      return unit;
    }
    return -1;
  }
  uint16_t *a = fsh_utf16(s), *b = fsh_utf16(needle);
  int64_t found = -1;
  for (int64_t i = from; found < 0 && i >= 0; i--) {
    if (memcmp(a + i, b, m * sizeof(uint16_t)) == 0) found = i;
  }
  fsh_rt_free(a);
  fsh_rt_free(b);
  return found;
}

int32_t fsh_rt_str_starts_with(fsh_str *s, fsh_str *needle, int64_t position) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle);
  position = fsh_clamp(position, n);
  if (m == 0) return 1;
  if (position + m > n) return 0;
  if (fsh_has_lone(needle)) return fsh_find_units(s, needle, position) == position;
  int half;
  int64_t at = fsh_seek(s, position, &half);
  return !half && at + needle->length <= s->length && memcmp(s->bytes + at, needle->bytes, needle->length) == 0;
}

int32_t fsh_rt_str_ends_with(fsh_str *s, fsh_str *needle, int64_t end) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle);
  end = fsh_clamp(end, n);
  if (m == 0) return 1;
  if (end - m < 0) return 0;
  if (fsh_has_lone(needle)) return fsh_find_units(s, needle, end - m) == end - m;
  int half;
  int64_t at = fsh_seek(s, end, &half);
  return !half && at - needle->length >= 0 && memcmp(s->bytes + at - needle->length, needle->bytes, needle->length) == 0;
}

// Writes UTF-16 unit u, below 0x10000, as WTF-8.
static int fsh_put(char *out, uint32_t u) {
  if (u < 0x80) {
    out[0] = u;
    return 1;
  }
  if (u < 0x800) {
    out[0] = 0xC0 | u >> 6;
    out[1] = 0x80 | (u & 0x3F);
    return 2;
  }
  out[0] = 0xE0 | u >> 12;
  out[1] = 0x80 | (u >> 6 & 0x3F);
  out[2] = 0x80 | (u & 0x3F);
  return 3;
}

// Bytes [a, b) of s, starting and ending at characters, sharing the block they live in.
static fsh_str *fsh_share(fsh_str *s, int64_t a, int64_t b) {
  if (b - a <= FSH_SMALL) return fsh_small_of(s->bytes + a, b - a);
  fsh_str *slice = fsh_rt_alloc(sizeof(fsh_str));
  slice->count = 1;
  slice->length = b - a;
  slice->bytes = s->bytes + a;
  slice->base = s->base ? s->base : s;
  fsh_rt_str_retain(slice->base);
  slice->units = -1;
  slice->crumbs = NULL;
  return slice;
}

// UTF-16 units [from, to) of s, with 0 <= from <= to <= its length. The slice shares the bytes
// of the block they live in; an end that cuts a pair makes it a copy holding that half as a
// lone surrogate.
// ponytail: a slice keeps its whole base alive, as a Swift substring does; copy small slices
// if pinned memory shows up.
static fsh_str *fsh_sub(fsh_str *s, int64_t from, int64_t to) {
  if (from == to) return fsh_small_of("", 0);
  FSH_OPEN(s);
  int cut_start, cut_end;
  int64_t a = fsh_seek(s, from, &cut_start), b = fsh_seek(s, to, &cut_end);
  const unsigned char *bytes = (const unsigned char *)s->bytes;
  fsh_str *slice;
  if (!cut_start && !cut_end) {
    slice = fsh_share(s, a, b);
  } else {
    int64_t start = cut_start ? a + 4 : a;
    slice = fsh_str_new(3 + (b - start) + 3);
    char *out = slice->own;
    int half = 1;
    int64_t at = a;
    if (cut_start) out += fsh_put(out, fsh_next(bytes, &at, &half));
    memcpy(out, s->bytes + start, b - start);
    out += b - start;
    half = 0;
    at = b;
    if (cut_end) out += fsh_put(out, fsh_next(bytes, &at, &half));
    slice->length = out - slice->own;
    slice = fsh_str_done(slice);
  }
  if (!fsh_small(slice)) slice->units = to - from;
  return slice;
}

// JavaScript's slice: a negative bound counts from the end, bounds clamp to the length, and
// reversed bounds give the empty string.
fsh_str *fsh_rt_str_slice(fsh_str *s, int64_t start, int64_t end, int32_t ended) {
  int64_t n = fsh_rt_str_units(s);
  if (!ended) end = n;
  start = start < 0 ? (start + n < 0 ? 0 : start + n) : (start > n ? n : start);
  end = end < 0 ? (end + n < 0 ? 0 : end + n) : (end > n ? n : end);
  return fsh_sub(s, start, start < end ? end : start);
}

// JavaScript's substring: bounds clamp to 0 and the length, and reversed bounds swap.
fsh_str *fsh_rt_str_substring(fsh_str *s, int64_t start, int64_t end, int32_t ended) {
  int64_t n = fsh_rt_str_units(s);
  if (!ended) end = n;
  start = start < 0 ? 0 : start > n ? n : start;
  end = end < 0 ? 0 : end > n ? n : end;
  return start < end ? fsh_sub(s, start, end) : fsh_sub(s, end, start);
}

// Whether this build aborts on a panic; the program's IR defines it, and this default serves a
// program without one.
__attribute__((weak)) const int32_t fsh_panic_abort = 0;

#ifndef __wasi__
static _Unwind_Reason_Code fsh_unwound(int version, _Unwind_Action actions, _Unwind_Exception_Class kind,
                                       struct _Unwind_Exception *exception, struct _Unwind_Context *context, void *data) {
  if (actions & _UA_END_OF_STACK) {
    fsh_panic_began = 1;
    exit(101);
  }
  return _URC_NO_REASON;
}
#endif

// Every panic: the message, after what was already printed, then an abort, or an unwind that
// runs each frame's drops and exits with 101 once it reaches the end of the stack.
// Each thread's token, which marks the locks it holds. A panic leaves its locks held, and the
// thread takes a new token, so a task it runs next waits for them rather than seeing its own.
static int32_t fsh_tokens = 0;
static _Thread_local int32_t fsh_token = 0;

// A debug build's shadow stack: a frame for each of the program's own functions that is running,
// pushed on entry and popped on return by the program's IR, naming the function and the call it
// is making. A release build never touches it.
typedef struct fsh_frame { const char *site; const char *name; struct fsh_frame *prev; } fsh_frame;
_Thread_local fsh_frame *fsh_rt_frames = NULL;
#ifdef FSH_PROFILE
static int fsh_prof_register(void);
static void fsh_prof_unregister(int slot);
static int fsh_prof_is_active(void);
#endif
// Where the task this thread is polling was spawned, and the panic's "panicked at" line.
static _Thread_local const char *fsh_spawned_at = NULL;
static _Thread_local const char *fsh_panic_line = NULL;

#ifdef FSH_LEAK_SITES
// A block's site: the innermost of the program's own frames, so a block std makes is charged to
// the program's call into std, and <runtime> when there is none.
static void fsh_site(fsh_block *b) {
  b->site = fsh_rt_frames ? fsh_rt_frames->site : NULL;
  b->name = fsh_rt_frames ? fsh_rt_frames->name : NULL;
}

typedef struct { const char *site; const char *name; int64_t count, bytes; } fsh_leak;

static int fsh_text_order(const char *a, const char *b) {
  return a == b ? 0 : !a ? -1 : !b ? 1 : strcmp(a, b);
}

// Sites are "file:line:col", ordered by file, then line, then column, as numbers.
static int fsh_site_order(const char *a, const char *b) {
  if (!a || !b) return fsh_text_order(a, b);
  const char *ca = strrchr(a, ':'), *cb = strrchr(b, ':');
  const char *la = ca, *lb = cb;
  while (la > a && la[-1] != ':') la--;
  while (lb > b && lb[-1] != ':') lb--;
  if (la == a || lb == b) return strcmp(a, b);
  size_t fa = la - 1 - a, fb = lb - 1 - b;
  int c = strncmp(a, b, fa < fb ? fa : fb);
  if (c || fa != fb) return c ? c : fa < fb ? -1 : 1;
  long long na = atoll(la), nb = atoll(lb);
  if (na != nb) return na < nb ? -1 : 1;
  na = atoll(ca + 1), nb = atoll(cb + 1);
  return na < nb ? -1 : na > nb;
}

static int fsh_by_site(const void *x, const void *y) {
  const fsh_leak *a = x, *b = y;
  int c = fsh_text_order(a->name, b->name);
  return c ? c : fsh_text_order(a->site, b->site);
}

// Largest group first: by count, then bytes, then where.
static int fsh_by_size(const void *x, const void *y) {
  const fsh_leak *a = x, *b = y;
  if (a->count != b->count) return a->count > b->count ? -1 : 1;
  if (a->bytes != b->bytes) return a->bytes > b->bytes ? -1 : 1;
  int c = fsh_site_order(a->site, b->site);
  return c ? c : fsh_text_order(a->name, b->name);
}

// Every block still live, grouped by site, after anything the program printed.
static void fsh_leak_report(void) {
  pthread_mutex_lock(&fsh_blocks_lock);
  int64_t n = 0, total = 0;
  for (fsh_block *b = fsh_blocks.next; b != &fsh_blocks; b = b->next) n++;
  fsh_leak *all = malloc((n ? n : 1) * sizeof(fsh_leak));
  if (!all) abort();
  n = 0;
  for (fsh_block *b = fsh_blocks.next; b != &fsh_blocks; b = b->next) {
    all[n++] = (fsh_leak){ b->site, b->name, 1, b->size };
    total += b->size;
  }
  pthread_mutex_unlock(&fsh_blocks_lock);
  qsort(all, n, sizeof(fsh_leak), fsh_by_site);
  int64_t groups = 0;
  for (int64_t i = 0; i < n; i++) {
    if (groups > 0 && fsh_by_site(&all[groups - 1], &all[i]) == 0) {
      all[groups - 1].count++;
      all[groups - 1].bytes += all[i].bytes;
    } else all[groups++] = all[i];
  }
  qsort(all, groups, sizeof(fsh_leak), fsh_by_size);
  fflush(NULL);
  fprintf(stderr, "fish: leaked %lld allocation%s (%lld byte%s)\n", (long long)n, n == 1 ? "" : "s", (long long)total, total == 1 ? "" : "s");
  for (int64_t i = 0; i < groups; i++) {
    fsh_leak *g = &all[i];
    fprintf(stderr, "  %lld allocation%s, %lld byte%s, ", (long long)g->count, g->count == 1 ? "" : "s", (long long)g->bytes, g->bytes == 1 ? "" : "s");
    if (!g->name) fputs("at <runtime>\n", stderr);
    else if (g->site) fprintf(stderr, "at %s in %s\n", g->site, g->name);
    else fprintf(stderr, "in %s\n", g->name);
  }
  free(all);
}
#endif

#ifdef FSH_HEAP_PROFILE
// The heap profiler: about one allocation in each 512 KiB allocated is sampled, by a countdown of
// bytes each thread draws from an exponential distribution, as Go's and tcmalloc's are, so a
// sample stands for 1 / (1 - e^(-size / 512 KiB)) allocations of its size. A sample charges the
// program's frames at that moment to a stack; its free takes back the live share. SIGUSR1 and the
// program's exit each write the profile, in pprof's format, to heap.<pid>.<n>.pb, or to the path
// FISH_HEAP_PROFILE names with .<n> added.
#define FSH_HEAP_RATE 524288.0
#define FSH_HEAP_DEPTH 64

typedef struct {
  int32_t depth;
  const char *names[FSH_HEAP_DEPTH];
  const char *sites[FSH_HEAP_DEPTH];
  uint64_t hash;
  double alloc_n, alloc_b, live_n, live_b;
} fsh_heap_stack;

static pthread_mutex_t fsh_heap_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_heap_stack *fsh_heap_stacks = NULL;
static int64_t fsh_heap_count = 0, fsh_heap_cap = 0;
// Open addressing over the stacks by hash: each slot holds a stack's index + 1.
static int64_t *fsh_heap_index = NULL;
static int64_t fsh_heap_slots = 0;
static _Thread_local double fsh_heap_left = -1;
static _Thread_local uint64_t fsh_heap_seed = 0;
static int32_t fsh_heap_snapshots = 0;

static double fsh_heap_draw(void) {
  if (fsh_heap_seed == 0) fsh_heap_seed = ((uint64_t)(uintptr_t)&fsh_heap_seed) ^ ((uint64_t)time(NULL) << 20) ^ 0x9E3779B97F4A7C15ULL;
  fsh_heap_seed ^= fsh_heap_seed << 13;
  fsh_heap_seed ^= fsh_heap_seed >> 7;
  fsh_heap_seed ^= fsh_heap_seed << 17;
  double u = ((double)(fsh_heap_seed >> 11) + 1.0) / 9007199254740993.0;
  return -log(u) * FSH_HEAP_RATE;
}

static double fsh_heap_scale(int64_t size) {
  double p = 1.0 - exp(-(double)size / FSH_HEAP_RATE);
  return p > 0 ? 1.0 / p : 1.0;
}

static void fsh_heap_grow(void) {
  int64_t slots = fsh_heap_slots ? fsh_heap_slots * 2 : 1024;
  int64_t *index = calloc((size_t)slots, sizeof(int64_t));
  if (!index) return;
  for (int64_t i = 0; i < fsh_heap_count; i++) {
    int64_t at = (int64_t)(fsh_heap_stacks[i].hash & (uint64_t)(slots - 1));
    while (index[at]) at = (at + 1) & (slots - 1);
    index[at] = i + 1;
  }
  free(fsh_heap_index);
  fsh_heap_index = index;
  fsh_heap_slots = slots;
}

// The stack the frames running now are, made if it's new; -1 when there's no room.
static int64_t fsh_heap_stack_now(void) {
  fsh_heap_stack s;
  s.depth = 0;
  s.hash = 1469598103934665603ULL;
  for (fsh_frame *f = fsh_rt_frames; f && s.depth < FSH_HEAP_DEPTH; f = f->prev) {
    s.names[s.depth] = f->name;
    s.sites[s.depth] = f->site;
    s.hash = (s.hash ^ (uint64_t)(uintptr_t)f->name) * 1099511628211ULL;
    s.hash = (s.hash ^ (uint64_t)(uintptr_t)f->site) * 1099511628211ULL;
    s.depth++;
  }
  if (fsh_heap_count * 2 >= fsh_heap_slots) fsh_heap_grow();
  if (!fsh_heap_slots) return -1;
  int64_t at = (int64_t)(s.hash & (uint64_t)(fsh_heap_slots - 1));
  while (fsh_heap_index[at]) {
    fsh_heap_stack *o = &fsh_heap_stacks[fsh_heap_index[at] - 1];
    if (o->hash == s.hash && o->depth == s.depth && memcmp(o->names, s.names, sizeof(char *) * s.depth) == 0 && memcmp(o->sites, s.sites, sizeof(char *) * s.depth) == 0) return fsh_heap_index[at] - 1;
    at = (at + 1) & (fsh_heap_slots - 1);
  }
  if (fsh_heap_count == fsh_heap_cap) {
    int64_t cap = fsh_heap_cap ? fsh_heap_cap * 2 : 256;
    fsh_heap_stack *grown = realloc(fsh_heap_stacks, (size_t)cap * sizeof *grown);
    if (!grown) return -1;
    fsh_heap_stacks = grown;
    fsh_heap_cap = cap;
  }
  s.alloc_n = s.alloc_b = s.live_n = s.live_b = 0;
  fsh_heap_stacks[fsh_heap_count] = s;
  fsh_heap_index[at] = fsh_heap_count + 1;
  return fsh_heap_count++;
}

static void fsh_heap_alloc(fsh_hblock *h) {
  h->stack = 0;
  if (fsh_heap_left < 0) fsh_heap_left = fsh_heap_draw();
  fsh_heap_left -= (double)h->size;
  if (fsh_heap_left >= 0) return;
  fsh_heap_left = fsh_heap_draw();
  double scale = fsh_heap_scale(h->size);
  pthread_mutex_lock(&fsh_heap_lock);
  int64_t i = fsh_heap_stack_now();
  if (i >= 0) {
    fsh_heap_stack *s = &fsh_heap_stacks[i];
    s->alloc_n += scale;
    s->alloc_b += scale * (double)h->size;
    s->live_n += scale;
    s->live_b += scale * (double)h->size;
    h->stack = i + 1;
  }
  pthread_mutex_unlock(&fsh_heap_lock);
}

static void fsh_heap_free(fsh_hblock *h) {
  double scale = fsh_heap_scale(h->size);
  pthread_mutex_lock(&fsh_heap_lock);
  fsh_heap_stack *s = &fsh_heap_stacks[h->stack - 1];
  s->live_n -= scale;
  s->live_b -= scale * (double)h->size;
  pthread_mutex_unlock(&fsh_heap_lock);
}

// pprof's protobuf, written by hand: varints, and messages built into buffers of their own so
// their lengths are known before they are written.
typedef struct { uint8_t *data; size_t length, capacity; } fsh_pb;

static void fsh_pb_bytes(fsh_pb *b, const void *data, size_t n) {
  if (b->length + n > b->capacity) {
    size_t cap = b->capacity ? b->capacity : 256;
    while (cap < b->length + n) cap *= 2;
    uint8_t *grown = realloc(b->data, cap);
    if (!grown) return;
    b->data = grown;
    b->capacity = cap;
  }
  memcpy(b->data + b->length, data, n);
  b->length += n;
}

static void fsh_pb_varint(fsh_pb *b, uint64_t v) {
  uint8_t out[10];
  size_t n = 0;
  do {
    out[n] = (uint8_t)(v & 0x7F);
    v >>= 7;
    if (v) out[n] |= 0x80;
    n++;
  } while (v);
  fsh_pb_bytes(b, out, n);
}

static void fsh_pb_int(fsh_pb *b, int field, uint64_t v) {
  fsh_pb_varint(b, (uint64_t)field << 3);
  fsh_pb_varint(b, v);
}

static void fsh_pb_sub(fsh_pb *b, int field, fsh_pb *inner) {
  fsh_pb_varint(b, ((uint64_t)field << 3) | 2);
  fsh_pb_varint(b, inner->length);
  fsh_pb_bytes(b, inner->data, inner->length);
  inner->length = 0;
}

// The string table, deduplicated by a linear scan.
// ponytail: linear lookups; a hash would matter only for profiles with tens of thousands of names.
typedef struct { const char **items; int64_t count, capacity; } fsh_pb_strings;

static int64_t fsh_pb_string(fsh_pb_strings *t, const char *s, size_t n) {
  for (int64_t i = 0; i < t->count; i++) if (strlen(t->items[i]) == n && memcmp(t->items[i], s, n) == 0) return i;
  if (t->count == t->capacity) {
    int64_t cap = t->capacity ? t->capacity * 2 : 64;
    const char **grown = realloc(t->items, (size_t)cap * sizeof(char *));
    if (!grown) return 0;
    t->items = grown;
    t->capacity = cap;
  }
  char *copy = malloc(n + 1);
  if (!copy) return 0;
  memcpy(copy, s, n);
  copy[n] = 0;
  t->items[t->count] = copy;
  return t->count++;
}

// A frame's site, "file:line:col", split into its file and line; a frame with none is line 0.
static void fsh_heap_site(const char *site, const char **file, size_t *file_length, int64_t *line) {
  *file = "";
  *file_length = 0;
  *line = 0;
  if (!site) return;
  const char *col = strrchr(site, ':');
  const char *at = col;
  while (at && at > site && at[-1] != ':') at--;
  if (!col || at == site) {
    *file = site;
    *file_length = strlen(site);
    return;
  }
  *file = site;
  *file_length = (size_t)(at - 1 - site);
  *line = atoll(at);
}

static void fsh_heap_write(void) {
  pthread_mutex_lock(&fsh_heap_lock);
  int32_t n = ++fsh_heap_snapshots;
  char path[1100];
  const char *named = getenv("FISH_HEAP_PROFILE");
  if (named && named[0]) snprintf(path, sizeof path, "%s.%d", named, n);
  else snprintf(path, sizeof path, "heap.%d.%d.pb", (int)getpid(), n);
  fsh_pb out = { 0 }, msg = { 0 }, inner = { 0 }, line = { 0 };
  fsh_pb_strings strings = { 0 };
  fsh_pb_string(&strings, "", 0);
  const char *types[4][2] = { { "alloc_objects", "count" }, { "alloc_space", "bytes" }, { "inuse_objects", "count" }, { "inuse_space", "bytes" } };
  for (int i = 0; i < 4; i++) {
    fsh_pb_int(&msg, 1, (uint64_t)fsh_pb_string(&strings, types[i][0], strlen(types[i][0])));
    fsh_pb_int(&msg, 2, (uint64_t)fsh_pb_string(&strings, types[i][1], strlen(types[i][1])));
    fsh_pb_sub(&out, 1, &msg);
  }
  // A location and a function for each frame of each stack: their ids are the frame's place
  // across the stacks, so nothing needs deduplicating but the strings.
  uint64_t next = 1;
  double total = 0;
  for (int64_t i = 0; i < fsh_heap_count; i++) {
    fsh_heap_stack *s = &fsh_heap_stacks[i];
    uint64_t first = next;
    for (int32_t d = 0; d < s->depth; d++, next++) {
      const char *file;
      size_t file_length;
      int64_t at;
      fsh_heap_site(s->sites[d], &file, &file_length, &at);
      const char *name = s->names[d] ? s->names[d] : "<runtime>";
      int64_t named_at = fsh_pb_string(&strings, name, strlen(name));
      int64_t file_at = fsh_pb_string(&strings, file, file_length);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_int(&msg, 2, (uint64_t)named_at);
      fsh_pb_int(&msg, 3, (uint64_t)named_at);
      fsh_pb_int(&msg, 4, (uint64_t)file_at);
      fsh_pb_sub(&out, 5, &msg);
      fsh_pb_int(&line, 1, next);
      fsh_pb_int(&line, 2, (uint64_t)at);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_sub(&msg, 4, &line);
      fsh_pb_sub(&out, 4, &msg);
    }
    if (s->depth == 0) {
      int64_t named_at = fsh_pb_string(&strings, "<runtime>", 9);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_int(&msg, 2, (uint64_t)named_at);
      fsh_pb_int(&msg, 3, (uint64_t)named_at);
      fsh_pb_sub(&out, 5, &msg);
      fsh_pb_int(&line, 1, next);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_sub(&msg, 4, &line);
      fsh_pb_sub(&out, 4, &msg);
      next++;
    }
    for (uint64_t id = first; id < next; id++) fsh_pb_varint(&inner, id);
    fsh_pb_sub(&msg, 1, &inner);
    double values[4] = { s->alloc_n, s->alloc_b, s->live_n, s->live_b };
    for (int v = 0; v < 4; v++) fsh_pb_varint(&inner, (uint64_t)(int64_t)(values[v] + 0.5));
    fsh_pb_sub(&msg, 2, &inner);
    fsh_pb_sub(&out, 2, &msg);
    total += s->live_b;
  }
  fsh_pb_int(&msg, 1, (uint64_t)fsh_pb_string(&strings, "space", 5));
  fsh_pb_int(&msg, 2, (uint64_t)fsh_pb_string(&strings, "bytes", 5));
  fsh_pb_sub(&out, 11, &msg);
  for (int64_t i = 0; i < strings.count; i++) {
    size_t length = strlen(strings.items[i]);
    fsh_pb_varint(&out, (6 << 3) | 2);
    fsh_pb_varint(&out, length);
    fsh_pb_bytes(&out, strings.items[i], length);
  }
  int64_t stacks = fsh_heap_count;
  pthread_mutex_unlock(&fsh_heap_lock);
  fsh_pb_int(&out, 12, (uint64_t)FSH_HEAP_RATE);
  FILE *f = fopen(path, "wb");
  if (!f || fwrite(out.data, 1, out.length, f) != out.length) fprintf(stderr, "fish heap profile: can't write '%s' (%s)\n", path, strerror(errno));
  else fprintf(stderr, "fish heap profile: %lld stacks, %.0f bytes live, written to %s\n", (long long)stacks, total, path);
  if (f) fclose(f);
  for (int64_t i = 0; i < strings.count; i++) free((void *)strings.items[i]);
  free(strings.items);
  free(out.data);
  free(msg.data);
  free(inner.data);
  free(line.data);
}

// SIGUSR1 wakes a thread of the profiler's own, which writes the profile outside the handler.
static int fsh_heap_pipe[2] = { -1, -1 };

static void fsh_heap_signal(int n) {
  (void)n;
  char one = 1;
  ssize_t wrote = write(fsh_heap_pipe[1], &one, 1);
  (void)wrote;
}

static void *fsh_heap_waiter(void *unused) {
  (void)unused;
  char one;
  while (read(fsh_heap_pipe[0], &one, 1) == 1 || errno == EINTR) fsh_heap_write();
  return NULL;
}

__attribute__((constructor)) static void fsh_heap_start(void) {
  if (pipe(fsh_heap_pipe) != 0) return;
  fcntl(fsh_heap_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_heap_pipe[1], F_SETFD, FD_CLOEXEC);
  pthread_t waiter;
  if (pthread_create(&waiter, NULL, fsh_heap_waiter, NULL) != 0) return;
  pthread_detach(waiter);
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fsh_heap_signal;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  sigaction(SIGUSR1, &sa, NULL);
}

__attribute__((destructor)) static void fsh_heap_end(void) {
  fsh_heap_write();
}
#endif

static void fsh_panic_at(const char *at) {
  fflush(NULL);
  fputs(at, stderr);
  fsh_panic_line = at;
}

// The stack, innermost first, numbered as Rust's is. The innermost frame is where the panic
// happened, unless that is inside std or one of its built-in modules, whose frames are hidden:
// then it is the frame's call into std.
static void fsh_backtrace(void) {
  if (!fsh_rt_frames) return;
  fputs("stack backtrace:\n", stderr);
  const char *at = fsh_panic_line && strncmp(fsh_panic_line, "panicked at ", 12) == 0 ? fsh_panic_line + 12 : NULL;
  if (at && (strncmp(at, "<fish std>", 10) == 0 || strncmp(at, "std:", 4) == 0)) at = NULL;
  int64_t n = 0;
  for (fsh_frame *f = fsh_rt_frames; f; f = f->prev, n++) {
    if (n == 64) {
      int64_t rest = 0;
      for (; f; f = f->prev) rest++;
      fprintf(stderr, "... %lld more frames\n", (long long)rest);
      break;
    }
    if (n == 0 && at) fprintf(stderr, "%4lld: %s at %.*s\n", (long long)n, f->name, (int)strcspn(at, "\n") - 1, at);
    else if (f->site) fprintf(stderr, "%4lld: %s at %s\n", (long long)n, f->name, f->site);
    else fprintf(stderr, "%4lld: %s\n", (long long)n, f->name);
  }
  if (fsh_spawned_at) fprintf(stderr, "spawned at %s\n", fsh_spawned_at);
}
// A panic's reason, without its "panicked at" line, kept for the task it ends: a TaskPanic's
// message, or what its awaiter's own panic names. A long one is cut short.
static _Thread_local char fsh_reason[1024];
static _Thread_local int32_t fsh_reason_given = 0;
static void fsh_panic_reason(const char *bytes, size_t length) {
  while (length > 0 && bytes[length - 1] == '\n') length--;
  // A cut lands on a character's first byte, so the reason stays valid text.
  if (length >= sizeof fsh_reason) {
    length = sizeof fsh_reason - 1;
    while (length > 0 && ((unsigned char)bytes[length] & 0xC0) == 0x80) length--;
  }
  memcpy(fsh_reason, bytes, length);
  fsh_reason[length] = 0;
  fsh_reason_given = 1;
}

// Tokens of threads that panicked holding a lock, so whoever waits for one is told rather than
// waiting forever: Rust's poisoning.
static pthread_mutex_t fsh_poison_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t *fsh_poison_tokens = NULL;
static int64_t fsh_poison_count = 0;
// A thread waiting on a held Lock or RwLock sleeps in one of these, picked by the word's address,
// as parking_lot's table does: whoever frees a word wakes its slot when a waiter is counted
// there, and a thread poisoning wakes them all to look at the holder again.
typedef struct { pthread_mutex_t lock; pthread_cond_t changed; int32_t waiters; } fsh_lock_park;
#define FSH_LOCK_PARKS 64
static fsh_lock_park fsh_lock_parks[FSH_LOCK_PARKS] = { [0 ... FSH_LOCK_PARKS - 1] = { PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, 0 } };

static fsh_lock_park *fsh_park_of(int32_t *word) {
  return &fsh_lock_parks[((uint64_t)(uintptr_t)word >> 2) * 0x9E3779B97F4A7C15ull >> 58];
}

// Called after the word changed with a sequentially consistent write: a sleeper counts itself
// before it reads the word, so either it sees the change or this sees it counted.
static void fsh_lock_wake(int32_t *word) {
  fsh_lock_park *p = fsh_park_of(word);
  if (__atomic_load_n(&p->waiters, __ATOMIC_SEQ_CST) == 0) return;
  pthread_mutex_lock(&p->lock);
  pthread_cond_broadcast(&p->changed);
  pthread_mutex_unlock(&p->lock);
}
// How many locks this thread holds, so a call into JS under one, which could wait forever on a
// callback JS runs that takes the same lock, is refused.
static _Thread_local int32_t fsh_locks_held = 0;
#ifdef FSH_LOCK_ORDER
// How many locks lock-order checking has this thread holding.
static _Thread_local int32_t fsh_order_depth = 0;
// The locks this thread holds, innermost last: the word, what it held while free, its id and
// where it was taken. Lock callbacks can't await, so they end innermost first.
typedef struct { int32_t *word; int32_t free; int32_t id; const char *at; } fsh_order_held;
static _Thread_local fsh_order_held *fsh_order_stack = NULL;
static _Thread_local int32_t fsh_order_room = 0;
#endif
// The RwLock words this thread reads under, innermost last.
static _Thread_local int32_t **fsh_reading = NULL;
static _Thread_local int64_t fsh_reading_count = 0, fsh_reading_capacity = 0;

// Frees the lists of what a runtime thread holds as it ends: nothing points at a thread's own
// once it is gone, so a leak checker would count them.
static void fsh_thread_leave(void) {
  free(fsh_reading);
  fsh_reading = NULL;
  fsh_reading_capacity = 0;
#ifdef FSH_LOCK_ORDER
  free(fsh_order_stack);
  fsh_order_stack = NULL;
  fsh_order_room = 0;
#endif
}
// How many Fish callbacks JS is running on this thread. A panic in one would unwind through the
// engine's frames, leaving its lock held, so it ends the program instead, as Rust's panics that
// would cross foreign frames do.
static _Thread_local int32_t fsh_in_js = 0;

void fsh_rt_panic(const char *message) {
#ifndef __wasi__
  static _Thread_local struct _Unwind_Exception exception;
#endif
  if (!fsh_reason_given) {
    const char *nl = strncmp(message, "panicked ", 9) == 0 ? strchr(message, '\n') : NULL;
    const char *reason = nl ? nl + 1 : message;
    fsh_panic_reason(reason, strlen(reason));
  }
  fsh_reason_given = 0;
  // A reader changed nothing, so its hold is given back rather than poisoning the lock, as in
  // Rust; the unwind skips the release after its callback.
  for (int64_t i = fsh_reading_count - 1; i >= 0; i--) {
    __atomic_sub_fetch(fsh_reading[i], 1, __ATOMIC_SEQ_CST);
    fsh_lock_wake(fsh_reading[i]);
  }
  fsh_locks_held -= (int32_t)fsh_reading_count;
  fsh_reading_count = 0;
  if (fsh_locks_held > 0 && fsh_token) {
    pthread_mutex_lock(&fsh_poison_lock);
    fsh_poison_tokens = realloc(fsh_poison_tokens, (fsh_poison_count + 1) * sizeof(int32_t));
    fsh_poison_tokens[fsh_poison_count] = fsh_token;
    __atomic_store_n(&fsh_poison_count, fsh_poison_count + 1, __ATOMIC_SEQ_CST);
    pthread_mutex_unlock(&fsh_poison_lock);
    // Taking each slot's lock waits out a sleeper between its look at the holder and its wait.
    for (int i = 0; i < FSH_LOCK_PARKS; i++) {
      pthread_mutex_lock(&fsh_lock_parks[i].lock);
      pthread_cond_broadcast(&fsh_lock_parks[i].changed);
      pthread_mutex_unlock(&fsh_lock_parks[i].lock);
    }
  }
  fsh_locks_held = 0;
  fsh_token = 0;
#ifdef FSH_LOCK_ORDER
  // The locks it held stay held, poisoned, under the token it gives up.
  fsh_order_depth = 0;
#endif
  fflush(NULL);
  fputs(message, stderr);
  if (strncmp(message, "panicked at ", 12) == 0) fsh_panic_line = message;
  fsh_backtrace();
  fsh_panic_line = NULL;
  // An unwind pops no frame, and a drop it runs may panic again: that panic starts from nothing,
  // rather than walking frames the unwind already left. A task's poller gets its own stack back.
  fsh_rt_frames = NULL;
#ifdef __wasi__
  // A module can't unwind, and WASI has no signal to abort with, so a panic ends it as one that
  // unwound to the end of the stack does.
  fsh_panic_began = 1;
  exit(101);
#endif
  if (fsh_panic_abort) abort();
  if (fsh_in_js > 0) {
    fsh_panic_began = 1;
    exit(101);
  }
#ifndef __wasi__
  exception.exception_class = 0x46495348; // "FISH"
  _Unwind_ForcedUnwind(&exception, fsh_unwound, NULL);
#endif
  fsh_panic_began = 1;
  exit(101);
}

typedef struct { char *data; int64_t length; int64_t capacity; } fsh_array;

// The bytes of count elements of size bytes, a count no buffer can hold panicking, as Rust's Vec
// does.
static int64_t fsh_array_bytes(int64_t count, int64_t size) {
  int64_t bytes;
  if (count < 0 || __builtin_mul_overflow(count, size, &bytes)) fsh_rt_panic("capacity overflow\n");
  return bytes;
}

// Makes room for one more element of size bytes, doubling the buffer when it is full.
void fsh_rt_array_reserve(fsh_array *a, int64_t size) {
  if (a->length < a->capacity) return;
  int64_t capacity = 4;
  if (a->capacity && __builtin_mul_overflow(a->capacity, 2, &capacity)) fsh_rt_panic("capacity overflow\n");
  char *data = fsh_rt_alloc(fsh_array_bytes(capacity, size));
  if (a->length) memcpy(data, a->data, a->length * size);
  fsh_rt_free(a->data);
  a->data = data;
  a->capacity = capacity;
}

// Makes room for at least more elements of size bytes past the length, doubling the buffer as it
// grows.
static void fsh_array_room(fsh_array *a, int64_t more, int64_t size) {
  int64_t need;
  if (more < 0 || __builtin_add_overflow(a->length, more, &need)) fsh_rt_panic("capacity overflow\n");
  if (need <= a->capacity) return;
  int64_t capacity = a->capacity ? a->capacity : 4;
  while (capacity < need) capacity = capacity > INT64_MAX / 2 ? need : capacity * 2;
  char *data = fsh_rt_alloc(fsh_array_bytes(capacity, size));
  if (a->length) memcpy(data, a->data, a->length * size);
  fsh_rt_free(a->data);
  a->data = data;
  a->capacity = capacity;
}

// Makes room for at least more elements beyond the length, as Rust's Vec::reserve does. A
// negative count is no count at all.
void fsh_rt_array_grow(fsh_array *a, int64_t more, int64_t size, const char *at) {
  if (more < 0 || more > INT64_MAX / (size ? size : 1) - a->length) {
    fsh_panic_at(at);
    fsh_rt_panic("capacity overflow\n");
  }
  if (a->length + more <= a->capacity) return;
  // Growing at least doubles, as pushes do, so a reserve before each push stays linear; from
  // nothing it gives exactly what was asked, as Rust's does.
  int64_t capacity = a->capacity <= INT64_MAX / 2 && a->capacity * 2 > a->length + more ? a->capacity * 2 : a->length + more;
  char *data = fsh_rt_alloc(fsh_array_bytes(capacity, size));
  if (a->length) memcpy(data, a->data, a->length * size);
  fsh_rt_free(a->data);
  a->data = data;
  a->capacity = capacity;
}

// Gives back the room past the length, the whole buffer when the array is empty.
void fsh_rt_array_shrink(fsh_array *a, int64_t size) {
  if (a->capacity == a->length) return;
  char *data = a->length ? fsh_rt_alloc(a->length * size) : NULL;
  if (a->length) memcpy(data, a->data, a->length * size);
  fsh_rt_free(a->data);
  a->data = data;
  a->capacity = a->length;
}

// Moves every element of from onto the end of a, then frees from's buffer, whose elements
// now belong to a.
void fsh_rt_array_extend(fsh_array *a, fsh_array *from, int64_t size) {
  fsh_array_room(a, from->length, size);
  if (from->length) memcpy(a->data + a->length * size, from->data, from->length * size);
  a->length += from->length;
  fsh_rt_free(from->data);
}

// Copies count bytes from from onto the end of the byte array a, growing it as pushes do.
void fsh_rt_bytes_append(fsh_array *a, const uint8_t *from, int64_t count) {
  fsh_array_room(a, count, 1);
  memcpy(a->data + a->length, from, (size_t)count);
  a->length += count;
}

// Opens count slots at index at, moving the elements from there up; the caller fills them.
void fsh_rt_array_open(fsh_array *a, int64_t at, int64_t count, int64_t size) {
  fsh_array_room(a, count, size);
  memmove(a->data + (at + count) * size, a->data + at * size, (a->length - at) * size);
  a->length += count;
}

// Moves count elements at index at out into a new array at out, closing the gap.
void fsh_rt_array_take(fsh_array *a, int64_t at, int64_t count, int64_t size, fsh_array *out) {
  out->data = count ? fsh_rt_alloc(count * size) : NULL;
  if (count) memcpy(out->data, a->data + at * size, count * size);
  out->length = out->capacity = count;
  memmove(a->data + at * size, a->data + (at + count) * size, (a->length - at - count) * size);
  a->length -= count;
}

// Moves count elements at index at out into a new array at out and leaves room there for items
// elements, moving the tail only by the difference; the caller fills the room.
void fsh_rt_array_splice(fsh_array *a, int64_t at, int64_t count, int64_t items, int64_t size, fsh_array *out) {
  out->data = count ? fsh_rt_alloc(count * size) : NULL;
  if (count) memcpy(out->data, a->data + at * size, count * size);
  out->length = out->capacity = count;
  if (items == count) return;
  if (items > count) fsh_array_room(a, items - count, size);
  memmove(a->data + (at + items) * size, a->data + (at + count) * size, (a->length - at - count) * size);
  a->length += items - count;
}

// Reverses the elements in place, a byte at a time.
void fsh_rt_array_reverse(fsh_array *a, int64_t size) {
  for (int64_t i = 0, j = a->length - 1; i < j; i++, j--) {
    char *x = a->data + i * size, *y = a->data + j * size;
    for (int64_t b = 0; b < size; b++) {
      char t = x[b];
      x[b] = y[b];
      y[b] = t;
    }
  }
}

// An array's buffer for this many bytes, or none for no elements.
void *fsh_rt_array_alloc(int64_t bytes) {
  return bytes == 0 ? NULL : fsh_rt_alloc(bytes);
}

// An array's elements, each all zero bits, as a value not yet set is.
void *fsh_rt_array_zeroed(int64_t bytes) {
  void *p = fsh_rt_array_alloc(bytes);
  if (p) memset(p, 0, bytes);
  return p;
}

// Bytes copied between typed arrays, or a number's bits taken as another's, for std's DataView.
void fsh_rt_bytes_copy(void *to, const void *from, int64_t count) {
  if (count > 0) memmove(to, from, count);
}

// A Map or a Set: its entries in insertion order, each a state word (0 never used, 1 live, 2
// removed), the key's hash, the key's bits, then the key and value as the program lays them out,
// and an open-addressing index of entry numbers plus one. A key's bits are a sized integer
// widened to 64 bits, a union's member index, or with strings set a string's pointer, whose
// bytes are hashed and compared. Removed entries stay in place, keeping the order, until the
// entries grow and the live ones are moved together.
typedef struct {
  int64_t state, hash, bits;
} fsh_entry;

typedef struct {
  uint8_t *entries;
  int64_t used, live, cap;
  int64_t *index;
  int64_t slots;
  int64_t size, key_at, value_at;
  int32_t strings;
  void (*drop_key)(void *);
  void (*drop_value)(void *);
} fsh_map;

// Deterministic simulation mode: activated when FISH_SIM_SEED is set in the environment.
// Drives map seeding, PRNG, virtual monotonic/wall clocks, single-threaded task scheduling,
// and an in-memory virtual TCP network with fault injection. Zero overhead when unset.
static int32_t fsh_sim_inited = 0;
static int32_t fsh_sim_active = 0;
static uint64_t fsh_sim_seed_val = 0;
static uint64_t fsh_sim_user_rng[4];
static uint64_t fsh_sim_sched_rng[4];
static int64_t fsh_sim_now_ns = 0;
static const int64_t FSH_SIM_EPOCH_MS = 1704067200000LL; // 2024-01-01T00:00:00.000Z
// Set on WASI, which gives a module one thread: the simulation's scheduler runs its tasks, on the
// real clocks, with the OS's randomness and without the fault injection.
static int32_t fsh_sim_real = 0;
#define FSH_VIRTUAL (fsh_sim_active && !fsh_sim_real)

// The real monotonic clock, which the scheduler's time follows when it runs on real time.
static int64_t fsh_mono_ns(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static void fsh_sim_tick(void) {
  if (fsh_sim_real) fsh_sim_now_ns = fsh_mono_ns();
}

static uint64_t fsh_sim_splitmix64(uint64_t *state) {
  uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
  return z ^ (z >> 31);
}

static uint64_t fsh_sim_rotl64(uint64_t x, int k) {
  return (x << k) | (x >> (64 - k));
}

static uint64_t fsh_sim_next_u64(uint64_t s[4]) {
  const uint64_t result = fsh_sim_rotl64(s[1] * 5, 7) * 9;
  const uint64_t t = s[1] << 17;
  s[2] ^= s[0];
  s[3] ^= s[1];
  s[1] ^= s[2];
  s[0] ^= s[3];
  s[2] ^= t;
  s[3] = fsh_sim_rotl64(s[3], 45);
  return result;
}

static double fsh_sim_next_f64(uint64_t s[4]) {
  return (double)(fsh_sim_next_u64(s) >> 11) * 0x1.0p-53;
}

static void fsh_sim_init(void) {
  if (fsh_sim_inited) return;
  fsh_sim_inited = 1;
  const char *env = getenv("FISH_SIM_SEED");
#ifdef __wasi__
  if (!env || !env[0]) {
    fsh_sim_active = 1;
    fsh_sim_real = 1;
    fsh_sim_tick();
    uint64_t seed = 0;
    if (getentropy(&seed, sizeof seed) != 0) seed = (uint64_t)fsh_sim_now_ns;
    uint64_t ss = seed ^ 0xbf58476d1ce4e5b9ULL;
    for (int i = 0; i < 4; i++) fsh_sim_sched_rng[i] = fsh_sim_splitmix64(&ss);
    return;
  }
#endif
  if (!env || !env[0]) return;
  const char *p = env;
  while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
  if (!*p || *p == '-' || *p == '+') {
    fprintf(stderr, "fish sim: invalid FISH_SIM_SEED '%s' (expected unsigned 64-bit integer)\n", env);
    fsh_abandoned = 1;
    exit(2);
  }
  errno = 0;
  char *end = NULL;
  unsigned long long parsed = strtoull(p, &end, 10);
  if (errno == ERANGE || end == p) {
    fprintf(stderr, "fish sim: invalid FISH_SIM_SEED '%s' (expected unsigned 64-bit integer)\n", env);
    fsh_abandoned = 1;
    exit(2);
  }
  while (*end == ' ' || *end == '\t' || *end == '\n' || *end == '\r') end++;
  if (*end != '\0') {
    fprintf(stderr, "fish sim: invalid FISH_SIM_SEED '%s' (expected unsigned 64-bit integer)\n", env);
    fsh_abandoned = 1;
    exit(2);
  }
  fsh_sim_active = 1;
  fsh_sim_seed_val = (uint64_t)parsed;
  fsh_sim_now_ns = 0;
  uint64_t su = fsh_sim_seed_val ^ 0x9e3779b97f4a7c15ULL;
  uint64_t ss = fsh_sim_seed_val ^ 0xbf58476d1ce4e5b9ULL;
  for (int i = 0; i < 4; i++) {
    fsh_sim_user_rng[i] = fsh_sim_splitmix64(&su);
    fsh_sim_sched_rng[i] = fsh_sim_splitmix64(&ss);
  }
}

__attribute__((constructor)) static void fsh_sim_boot(void) {
  fsh_sim_init();
}

// Set once before main, so every thread hashes with the same seed. A top-level const's table is
// made by another constructor, which may run first, so whichever comes first seeds it.
static uint64_t fsh_map_seed = 0;

__attribute__((constructor)) static void fsh_map_seeding(void) {
  fsh_sim_init();
  if (fsh_map_seed != 0) return;
  if (FSH_VIRTUAL) {
    uint64_t st = fsh_sim_seed_val ^ 0x243f6a8885a308d3ULL;
    fsh_map_seed = fsh_sim_splitmix64(&st) | 1;
    return;
  }
  if (getentropy(&fsh_map_seed, sizeof fsh_map_seed) != 0) fsh_map_seed = (uint64_t)(intptr_t)&fsh_map_seed;
  fsh_map_seed |= 1;
}

// ponytail: a seeded multiplicative hash, not SipHash; use SipHash-1-3 if hash flooding matters
static uint64_t fsh_map_hash(fsh_map *m, int64_t bits) {
  uint64_t h = fsh_map_seed;
  if (m->strings) {
    // The bytes eight at a time, the last word padded with zeros, then the length, so a small
    // string hashes from its word as the same text in a block does.
    fsh_str *s = (fsh_str *)(intptr_t)bits;
    int64_t length = fsh_len(s);
    if (fsh_small(s)) {
      if (length > 0) h = (h ^ (uint64_t)bits >> 8) * 0x9e3779b97f4a7c15ull;
    } else {
      int64_t i = 0;
      for (; i + 8 <= length; i += 8) {
        uint64_t w;
        memcpy(&w, s->bytes + i, 8);
        h = (h ^ w) * 0x9e3779b97f4a7c15ull;
      }
      if (i < length) {
        uint64_t w = 0;
        memcpy(&w, s->bytes + i, length - i);
        h = (h ^ w) * 0x9e3779b97f4a7c15ull;
      }
    }
    h ^= (uint64_t)length;
  } else {
    h ^= (uint64_t)bits;
  }
  h = (h ^ (h >> 30)) * 0xbf58476d1ce4e5b9ull;
  h = (h ^ (h >> 27)) * 0x94d049bb133111ebull;
  return h ^ (h >> 31);
}

// A key's hash as a table of such keys hashes it, from its top half: a table picks its slot from
// the bottom bits, so a ConcurrentMap picking a shard from the same bits would crowd each shard.
uint64_t fsh_rt_key_hash(int64_t bits, int32_t strings) {
  fsh_map m = {0};
  m.strings = strings;
  return fsh_map_hash(&m, bits) >> 32;
}

static int fsh_map_same(fsh_map *m, int64_t a, int64_t b) {
  if (!m->strings) return a == b;
  if (a == b) return 1;
  fsh_str *x = (fsh_str *)(intptr_t)a, *y = (fsh_str *)(intptr_t)b;
  if (fsh_small(x) && fsh_small(y)) return 0;
  FSH_OPEN(x);
  FSH_OPEN(y);
  return x->length == y->length && memcmp(x->bytes, y->bytes, x->length) == 0;
}

static fsh_entry *fsh_map_entry(fsh_map *m, int64_t i) {
  return (fsh_entry *)(m->entries + i * m->size);
}

static void fsh_map_reindex(fsh_map *m) {
  fsh_rt_free(m->index);
  m->slots = 8;
  while (m->slots < m->cap * 2) m->slots *= 2;
  m->index = fsh_rt_alloc(m->slots * sizeof(int64_t));
  memset(m->index, 0, m->slots * sizeof(int64_t));
  for (int64_t i = 0; i < m->used; i++) {
    fsh_entry *e = fsh_map_entry(m, i);
    if (e->state != 1) continue;
    uint64_t at = (uint64_t)e->hash & (m->slots - 1);
    while (m->index[at]) at = (at + 1) & (m->slots - 1);
    m->index[at] = i + 1;
  }
}

fsh_map *fsh_rt_map_new(int64_t size, int64_t key_at, int64_t value_at, int32_t strings, void (*drop_key)(void *), void (*drop_value)(void *)) {
  fsh_map_seeding();
  fsh_map *m = fsh_rt_alloc(sizeof(fsh_map));
  *m = (fsh_map){NULL, 0, 0, 0, NULL, 0, size, key_at, value_at, strings, drop_key, drop_value};
  return m;
}

// The entry holding a key, or -1.
int64_t fsh_rt_map_find(fsh_map *m, int64_t bits) {
  if (m->live == 0) return -1;
  uint64_t h = fsh_map_hash(m, bits);
  for (uint64_t at = h & (m->slots - 1); m->index[at]; at = (at + 1) & (m->slots - 1)) {
    fsh_entry *e = fsh_map_entry(m, m->index[at] - 1);
    if (e->state == 1 && e->hash == (int64_t)h && fsh_map_same(m, e->bits, bits)) return m->index[at] - 1;
  }
  return -1;
}

// The entry for a key, made at the end when the key is new; *found says whether it was there.
void *fsh_rt_map_insert(fsh_map *m, int64_t bits, int32_t *found) {
  int64_t i = fsh_rt_map_find(m, bits);
  *found = i >= 0;
  if (i >= 0) return fsh_map_entry(m, i);
  if (m->used == m->cap) {
    if (m->live <= m->used / 2 && m->used > 0) {
      int64_t to = 0;
      for (int64_t from = 0; from < m->used; from++) {
        if (fsh_map_entry(m, from)->state != 1) continue;
        if (to != from) memcpy(fsh_map_entry(m, to), fsh_map_entry(m, from), m->size);
        to++;
      }
      m->used = to;
    } else {
      m->cap = m->cap ? m->cap * 2 : 4;
      uint8_t *grown = fsh_rt_alloc(m->cap * m->size);
      if (m->used) memcpy(grown, m->entries, m->used * m->size);
      fsh_rt_free(m->entries);
      m->entries = grown;
    }
    fsh_map_reindex(m);
  }
  fsh_entry *e = fsh_map_entry(m, m->used);
  *e = (fsh_entry){1, (int64_t)fsh_map_hash(m, bits), bits};
  uint64_t at = (uint64_t)e->hash & (m->slots - 1);
  while (m->index[at]) at = (at + 1) & (m->slots - 1);
  m->index[at] = ++m->used;
  m->live++;
  return e;
}

// The entry a key was in, marked removed for the caller to drop its key and value, or NULL.
void *fsh_rt_map_remove(fsh_map *m, int64_t bits) {
  int64_t i = fsh_rt_map_find(m, bits);
  if (i < 0) return NULL;
  fsh_entry *e = fsh_map_entry(m, i);
  e->state = 2;
  m->live--;
  return e;
}

// Entry i, live or removed, for i below the number used.
void *fsh_rt_map_at(fsh_map *m, int64_t i) {
  return fsh_map_entry(m, i);
}

// A dictionary's entries in the order JavaScript gives an object's keys: those that are array
// indexes ascending, then the rest as they were made, then the removed ones. The table keeps
// insertion order; this order is the caller's, read while it reads the entries, then freed.
typedef struct {
  uint64_t n;
  int64_t i;
} fsh_dict_index;

static int fsh_dict_index_cmp(const void *a, const void *b) {
  uint64_t x = ((const fsh_dict_index *)a)->n, y = ((const fsh_dict_index *)b)->n;
  return x < y ? -1 : x > y;
}

// Whether a key is an array index: a canonical decimal integer below 2^32 - 1.
static int fsh_dict_numeric(fsh_str *s, uint64_t *n) {
  FSH_OPEN(s);
  if (s->length == 0 || s->length > 10 || (s->length > 1 && s->bytes[0] == '0')) return 0;
  uint64_t v = 0;
  for (int64_t i = 0; i < s->length; i++) {
    if (s->bytes[i] < '0' || s->bytes[i] > '9') return 0;
    v = v * 10 + (uint64_t)(s->bytes[i] - '0');
  }
  *n = v;
  return v < 4294967295ull;
}

int64_t *fsh_rt_dict_order(fsh_map *m) {
  int64_t *order = fsh_rt_alloc((m->used + 1) * sizeof(int64_t));
  fsh_dict_index *numbers = fsh_rt_alloc((m->used + 1) * sizeof(fsh_dict_index));
  int64_t count = 0, at = 0;
  for (int64_t i = 0; i < m->used; i++) {
    uint8_t *e = m->entries + i * m->size;
    uint64_t n;
    if (((fsh_entry *)e)->state == 1 && fsh_dict_numeric(*(fsh_str **)(e + m->key_at), &n)) numbers[count++] = (fsh_dict_index){n, i};
  }
  qsort(numbers, (size_t)count, sizeof(fsh_dict_index), fsh_dict_index_cmp);
  for (int64_t i = 0; i < count; i++) order[at++] = numbers[i].i;
  for (int64_t i = 0; i < m->used; i++) {
    uint8_t *e = m->entries + i * m->size;
    uint64_t n;
    if (((fsh_entry *)e)->state == 1 && !fsh_dict_numeric(*(fsh_str **)(e + m->key_at), &n)) order[at++] = i;
  }
  for (int64_t i = 0; i < m->used; i++) if (((fsh_entry *)(m->entries + i * m->size))->state != 1) order[at++] = i;
  fsh_rt_free(numbers);
  return order;
}

void *fsh_rt_dict_at(fsh_map *m, int64_t *order, int64_t i) {
  return fsh_map_entry(m, order[i]);
}

int64_t fsh_rt_map_used(fsh_map *m) {
  return m->used;
}

int64_t fsh_rt_map_size(fsh_map *m) {
  return m->live;
}

void fsh_rt_map_clear(fsh_map *m) {
  int64_t used = m->used;
  m->used = m->live = 0;
  for (int64_t i = 0; i < used; i++) {
    uint8_t *e = m->entries + i * m->size;
    if (((fsh_entry *)e)->state != 1) continue;
    if (m->drop_key) m->drop_key(e + m->key_at);
    if (m->drop_value) m->drop_value(e + m->value_at);
  }
  if (m->index) memset(m->index, 0, m->slots * sizeof(int64_t));
}

void fsh_rt_map_free(fsh_map *m) {
  if (!m) return;
  fsh_rt_map_clear(m);
  fsh_rt_free(m->entries);
  fsh_rt_free(m->index);
  fsh_rt_free(m);
}

// A copy of the table with its keys and values as bits, for the caller to copy each live one in
// place; until it does, the copy holds no live entry.
fsh_map *fsh_rt_map_copy(fsh_map *m) {
  fsh_map *c = fsh_rt_alloc(sizeof(fsh_map));
  *c = *m;
  c->entries = NULL;
  c->index = NULL;
  c->live = 0;
  if (m->cap) {
    c->entries = fsh_rt_alloc(m->cap * m->size);
    memcpy(c->entries, m->entries, m->used * m->size);
    c->index = fsh_rt_alloc(m->slots * sizeof(int64_t));
    memcpy(c->index, m->index, m->slots * sizeof(int64_t));
  }
  for (int64_t i = 0; i < c->used; i++) if (fsh_map_entry(c, i)->state == 1) fsh_map_entry(c, i)->state = 3;
  return c;
}

// Marks a copied entry live once its key and value are copied in.
void fsh_rt_map_copied(fsh_map *m, int64_t i, int64_t bits) {
  fsh_entry *e = fsh_map_entry(m, i);
  e->state = 1;
  e->bits = bits;
  m->live++;
}

static void fsh_add(fsh_array *out, fsh_str *s) {
  fsh_rt_array_reserve(out, sizeof(fsh_str *));
  ((fsh_str **)out->data)[out->length++] = s;
}

// JavaScript's split by a string, into at most limit parts (taken modulo 2^32, as JavaScript
// does): no separator gives the whole string; an empty one gives each UTF-16 unit.
void fsh_rt_str_split(fsh_array *out, fsh_str *s, fsh_str *separator, int64_t limit) {
  out->data = NULL;
  out->length = out->capacity = 0;
  uint32_t most = (uint32_t)limit;
  if (most == 0) return;
  int64_t n = fsh_rt_str_units(s);
  if (!separator) {
    fsh_rt_str_retain(s);
    return fsh_add(out, s);
  }
  int64_t m = fsh_rt_str_units(separator);
  if (m == 0) {
    for (int64_t i = 0; i < n && out->length < most; i++) fsh_add(out, fsh_sub(s, i, i + 1));
    return;
  }
  int64_t from = 0;
  if (fsh_has_lone(separator)) {
    // A separator holding a lone surrogate is matched by units, converted once.
    uint16_t *a = fsh_utf16(s), *b = fsh_utf16(separator);
    for (int64_t i = 0; out->length < most && i + m <= n;) {
      if (memcmp(a + i, b, m * sizeof(uint16_t)) != 0) {
        i++;
        continue;
      }
      fsh_add(out, fsh_sub(s, from, i));
      from = i += m;
    }
    fsh_rt_free(a);
    fsh_rt_free(b);
  } else {
    for (int64_t at; out->length < most && (at = fsh_rt_str_index_of(s, separator, from)) >= 0; from = at + m) fsh_add(out, fsh_sub(s, from, at));
  }
  if (out->length < most) fsh_add(out, fsh_sub(s, from, n));
}

// JavaScript's whitespace and line terminators, which trim removes.
static int fsh_space(uint32_t c) {
  return (c >= 0x09 && c <= 0x0D) || c == 0x20 || c == 0xA0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200A) ||
         c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF;
}

// Trims whitespace from the start (1), the end (2) or both (3), sharing what is left.
fsh_str *fsh_rt_str_trim(fsh_str *s, int32_t sides) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t a = 0, b = s->length;
  int half = 0;
  while (sides & 1 && a < b) {
    int64_t next = a;
    if (!fsh_space(fsh_next(p, &next, &half)) || half) break;
    a = next;
  }
  while (sides & 2 && b > a) {
    int64_t start = b - 1;
    while (start > a && (p[start] & 0xC0) == 0x80) start--;
    int64_t at = start;
    half = 0;
    if (!fsh_space(fsh_next(p, &at, &half)) || half) break;
    b = start;
  }
  return fsh_share(s, a, b);
}

// Joins parts, then releases them: what building a string from slices ends with.
static fsh_str *fsh_join_parts(fsh_str **parts, int64_t n) {
  fsh_str *joined = fsh_rt_str_join(parts, n);
  for (int64_t i = 0; i < n; i++) fsh_rt_str_release(parts[i]);
  return joined;
}

// Parts of a string being built, joined and released once all are in.
typedef struct {
  fsh_str **items;
  int64_t count, room;
} fsh_parts;

static void fsh_parts_add(fsh_parts *p, fsh_str *part) {
  if (p->count == p->room) {
    int64_t room = p->room ? p->room * 2 : 8;
    fsh_str **items = fsh_rt_alloc(room * sizeof(fsh_str *));
    if (p->count) memcpy(items, p->items, p->count * sizeof(fsh_str *));
    fsh_rt_free(p->items);
    p->items = items;
    p->room = room;
  }
  p->items[p->count++] = part;
}

static fsh_str *fsh_parts_join(fsh_parts *p) {
  fsh_str *joined = fsh_join_parts(p->items, p->count);
  fsh_rt_free(p->items);
  return joined;
}

// A string replacement for the match of s from unit at to end, n units long: in it $$ is $,
// $& the match, $ and a backtick (0x60) what comes before it, and $' what comes after, as
// JavaScript's replace and replaceAll with a string pattern read it.
static void fsh_replacement(fsh_parts *p, fsh_str *s, fsh_str *replacement, int64_t at, int64_t end, int64_t n) {
  FSH_OPEN(replacement);
  const char *r = replacement->bytes;
  int64_t from = 0;
  for (int64_t i = 0; i + 1 < replacement->length; i++) {
    if (r[i] != '$' || (r[i + 1] != '$' && r[i + 1] != '&' && r[i + 1] != 0x60 && r[i + 1] != '\'')) continue;
    fsh_parts_add(p, fsh_share(replacement, from, r[i + 1] == '$' ? i + 1 : i));
    if (r[i + 1] == '&') fsh_parts_add(p, fsh_sub(s, at, end));
    else if (r[i + 1] == 0x60) fsh_parts_add(p, fsh_sub(s, 0, at));
    else if (r[i + 1] == '\'') fsh_parts_add(p, fsh_sub(s, end, n));
    from = i + 2;
    i++;
  }
  fsh_parts_add(p, fsh_share(replacement, from, replacement->length));
}

// JavaScript's replace with a string pattern: the first match is replaced.
fsh_str *fsh_rt_str_replace(fsh_str *s, fsh_str *pattern, fsh_str *replacement) {
  int64_t at = fsh_rt_str_index_of(s, pattern, 0);
  if (at < 0) {
    fsh_rt_str_retain(s);
    return s;
  }
  int64_t n = fsh_rt_str_units(s), end = at + fsh_rt_str_units(pattern);
  fsh_parts p = { 0 };
  fsh_parts_add(&p, fsh_sub(s, 0, at));
  fsh_replacement(&p, s, replacement, at, end, n);
  fsh_parts_add(&p, fsh_sub(s, end, n));
  return fsh_parts_join(&p);
}

// JavaScript's replaceAll with a string pattern: every match, left to right and not
// overlapping; an empty pattern matches before every unit and at the end.
fsh_str *fsh_rt_str_replace_all(fsh_str *s, fsh_str *pattern, fsh_str *replacement) {
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(pattern);
  fsh_parts p = { 0 };
  int64_t last = 0;
  for (int64_t at = fsh_rt_str_index_of(s, pattern, 0); at >= 0 && at <= n;) {
    fsh_parts_add(&p, fsh_sub(s, last, at));
    fsh_replacement(&p, s, replacement, at, at + m, n);
    last = at + m;
    if (m == 0 && at == n) break;
    at = fsh_rt_str_index_of(s, pattern, m == 0 ? at + 1 : at + m);
  }
  fsh_parts_add(&p, fsh_sub(s, last, n));
  return fsh_parts_join(&p);
}

// One code point's UTF-8, a surrogate's as the 3-byte form Fish keeps a lone one in.
static int fsh_put_point(char *out, uint32_t c) {
  if (c < 0x80) { out[0] = c; return 1; }
  if (c < 0x800) { out[0] = 0xC0 | c >> 6; out[1] = 0x80 | (c & 0x3F); return 2; }
  if (c < 0x10000) { out[0] = 0xE0 | c >> 12; out[1] = 0x80 | (c >> 6 & 0x3F); out[2] = 0x80 | (c & 0x3F); return 3; }
  out[0] = 0xF0 | c >> 18; out[1] = 0x80 | (c >> 12 & 0x3F); out[2] = 0x80 | (c >> 6 & 0x3F); out[3] = 0x80 | (c & 0x3F);
  return 4;
}

// Code points as UTF-8, a high and a low surrogate side by side joining into their
// character, as they do in JavaScript's UTF-16; the units they make are counted.
static fsh_str *fsh_from_points(const uint32_t *points, int64_t n) {
  fsh_str *s = fsh_str_new(n * 4);
  char *at = (char *)s->own;
  int64_t units = 0;
  for (int64_t i = 0; i < n; i++) {
    uint32_t c = points[i];
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n && points[i + 1] >= 0xDC00 && points[i + 1] <= 0xDFFF) {
      c = 0x10000 + ((c - 0xD800) << 10) + (points[++i] - 0xDC00);
    }
    units += c >= 0x10000 ? 2 : 1;
    at += fsh_put_point(at, c);
  }
  s->length = at - (char *)s->own;
  s->units = units;
  return fsh_str_done(s);
}

// String.fromCharCode: UTF-16 units.
fsh_str *fsh_rt_str_from_units(const uint16_t *units, int64_t n) {
  uint32_t *points = fsh_rt_alloc((n + 1) * sizeof(uint32_t));
  for (int64_t i = 0; i < n; i++) points[i] = units[i];
  fsh_str *s = fsh_from_points(points, n);
  fsh_rt_free(points);
  return s;
}

// String.fromCodePoint: one past 0x10FFFF is a panic, as JavaScript throws a RangeError for it.
fsh_str *fsh_rt_str_from_points(const uint32_t *points, int64_t n, const char *where) {
  for (int64_t i = 0; i < n; i++) {
    if (points[i] <= 0x10FFFF) continue;
    fsh_panic_at(where);
    char reason[64];
    snprintf(reason, sizeof reason, "invalid code point %u\n", points[i]);
    fsh_rt_panic(reason);
  }
  return fsh_from_points(points, n);
}

// The most bytes a string made by repeating may hold. Past it, making one panics, as
// JavaScript throws a RangeError; a usize count past i64's range arrives negative.
#define FSH_MAX_BYTES ((int64_t)1 << 40)

static void fsh_too_long(const char *at) {
  fsh_panic_at(at);
  fsh_rt_panic("invalid string length\n");
}

fsh_str *fsh_rt_str_repeat(fsh_str *s, int64_t count, const char *at) {
  if (count < 0) fsh_too_long(at);
  FSH_OPEN(s);
  if (count == 0 || s->length == 0) return fsh_small_of("", 0);
  if (count > FSH_MAX_BYTES / s->length) fsh_too_long(at);
  const unsigned char *b = (const unsigned char *)s->bytes;
  // A string ending in a lone high surrogate and starting with a lone low one joins a pair at
  // each seam, which joining does; at least six bytes each, the parts are no more than the text.
  if (s->length >= 6 && fsh_high_at(b + s->length - 3) && fsh_low_at(b)) {
    fsh_str **parts = fsh_rt_alloc(count * sizeof(fsh_str *));
    for (int64_t i = 0; i < count; i++) {
      fsh_rt_str_retain(s);
      parts[i] = s;
    }
    fsh_str *result = fsh_join_parts(parts, count);
    fsh_rt_free(parts);
    return result;
  }
  fsh_str *result = fsh_str_new(s->length * count);
  for (int64_t i = 0; i < count; i++) memcpy(result->own + i * s->length, s->bytes, s->length);
  int64_t known = __atomic_load_n(&s->units, __ATOMIC_ACQUIRE);
  result->units = known >= 0 ? known * count : -1;
  return fsh_str_done(result);
}

// JavaScript's padStart (start) or padEnd: the fill, a space by default, repeated and cut to
// make the string length units long.
fsh_str *fsh_rt_str_pad(fsh_str *s, int64_t length, fsh_str *fill, int32_t start, const char *at) {
  int64_t n = fsh_rt_str_units(s);
  fsh_str *space = fill ? NULL : fsh_str_of(" ", 1);
  if (!fill) fill = space;
  int64_t m = fsh_rt_str_units(fill);
  // An empty fill leaves the string as it is, however long it was asked to be. A length too
  // long to make panics before anything is held, so the unwind has nothing here to drop.
  if (m > 0 && (length < 0 || (length > n && (length - n) / m > FSH_MAX_BYTES / fsh_len(fill)))) {
    fsh_rt_str_release(space);
    fsh_too_long(at);
  }
  if (length <= n || m == 0) {
    fsh_rt_str_release(space);
    fsh_rt_str_retain(s);
    return s;
  }
  int64_t missing = length - n;
  fsh_rt_str_retain(s);
  fsh_str *body = fsh_rt_str_repeat(fill, missing / m, at), *rest = fsh_sub(fill, 0, missing % m);
  fsh_str *parts[3] = { s, body, rest };
  if (start) {
    parts[0] = body;
    parts[1] = rest;
    parts[2] = s;
  }
  fsh_str *result = fsh_join_parts(parts, 3);
  fsh_rt_str_release(space);
  return result;
}

// An index past the end panics as Rust's does; at is the "panicked at" line.
void fsh_rt_panic_bounds(const char *at, int64_t length, int64_t index) {
  char reason[96];
  snprintf(reason, sizeof reason, "index out of bounds: the len is %lld but the index is %llu\n", (long long)length, (unsigned long long)index);
  fsh_panic_at(at);
  fsh_rt_panic(reason);
}

// The same for an index that counts back from the end when negative, shown as written.
void fsh_rt_panic_index(const char *at, int64_t length, int64_t index) {
  char reason[96];
  snprintf(reason, sizeof reason, "index out of bounds: the len is %lld but the index is %lld\n", (long long)length, (long long)index);
  fsh_panic_at(at);
  fsh_rt_panic(reason);
}

// An assertion's panic, its message the reason; at is the "panicked at" line. The message is
// released here, as the panic unwinds past the statement that would release it.
void fsh_rt_panic_assert(const char *at, fsh_str *message) {
  fsh_str *text = message ? message : fsh_small_of("", 0);
  FSH_OPEN(text);
  size_t length = text->length;
  fsh_panic_at(at);
  if (length > 0) fwrite(text->bytes, 1, length, stderr);
  fsh_panic_reason(length > 0 ? text->bytes : "", length);
  fsh_rt_str_release(message);
  fsh_rt_panic("\n");
}

// A Rust panic's message, which may hold NULs.
typedef struct { size_t length; char bytes[]; } fsh_rust_message;

// A panic a Rust function's shim caught: its message, kept where the call that raises it reads it.
void fsh_rt_rust_panicked(fsh_rust_message **out, const char *message, size_t length) {
  fsh_rust_message *copy = malloc(sizeof(fsh_rust_message) + length);
  if (!copy) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  copy->length = length;
  memcpy(copy->bytes, message, length);
  *out = copy;
}

// The Fish panic a Rust panic becomes at its call; at is the "panicked at" line.
void fsh_rt_panic_rust(const char *at, fsh_rust_message *reason) {
  fsh_panic_at(at);
  fwrite(reason->bytes, 1, reason->length, stderr);
  fsh_panic_reason(reason->bytes, reason->length);
  fsh_rt_panic("\n");
}

// A Fish string's bytes for Rust to read, WTF-8, a lone surrogate in its 3-byte form. Rust reads
// a small string's bytes from its word itself, so s is a block.
const char *fsh_rt_rust_str_bytes(fsh_str *s, int64_t *length) {
  *length = s ? s->length : 0;
  return s ? s->bytes : "";
}

// A string Rust gives Fish, its bytes UTF-8, copied into a Fish string.
fsh_str *fsh_rt_rust_str(const char *bytes, int64_t length) {
  return fsh_str_of(bytes, length);
}

// After a Rust value's drop: a panic in it, which the shim handed back, raised as a Fish panic.
void fsh_rt_rust_dropped(fsh_rust_message **caught, const char *at) {
  if (*caught) fsh_rt_panic_rust(at, *caught);
}

// a < b, a === b and a > b as -1, 0 and 1, by UTF-16 code units as JavaScript orders strings.
// Past the bytes they share, both are read unit by unit from the character they differ in.
int32_t fsh_rt_str_compare(fsh_str *a, fsh_str *b) {
  if (a == b) return 0;
  FSH_OPEN(a);
  FSH_OPEN(b);
  int64_t n = a->length < b->length ? a->length : b->length;
  int64_t i = 0;
  while (i < n && a->bytes[i] == b->bytes[i]) i++;
  while (i > 0 && i < n && ((unsigned char)a->bytes[i] & 0xC0) == 0x80) i--;
  int64_t x = i, y = i;
  int hx = 0, hy = 0;
  while (x < a->length && y < b->length) {
    uint32_t u = fsh_next((const unsigned char *)a->bytes, &x, &hx), v = fsh_next((const unsigned char *)b->bytes, &y, &hy);
    if (u != v) return u < v ? -1 : 1;
  }
  return x < a->length ? 1 : y < b->length ? -1 : 0;
}

// FNV-1a over the first 16 UTF-16 units from seed, as the compiler's stringHash computes it for
// the strings a many-armed switch or match tests.
uint32_t fsh_rt_str_hash(fsh_str *s, uint32_t seed) {
  FSH_OPEN(s);
  uint32_t h = 2166136261u ^ seed;
  int64_t at = 0;
  int half = 0;
  for (int n = 0; n < 16 && at < s->length; n++) h = (h ^ fsh_next((const unsigned char *)s->bytes, &at, &half)) * 16777619u;
  return h;
}

static void fsh_print_bytes(FILE *out, const char *bytes, size_t n);

// A lone surrogate prints as U+FFFD, as a terminal shows one JavaScript prints.
void fsh_rt_str_print(int32_t stream, fsh_str *s) {
  FILE *out = stream == 2 ? stderr : stdout;
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes, *end = p + s->length, *from = p;
  for (; p + 2 < end; p++) {
    if (!fsh_high_at(p) && !fsh_low_at(p)) continue;
    fsh_print_bytes(out, (const char *)from, p - from);
    fsh_print_bytes(out, "\xEF\xBF\xBD", 3);
    from = p + 3;
    p += 2;
  }
  fsh_print_bytes(out, (const char *)from, end - from);
}

// A NUL-terminated copy of a string's bytes for C, freed with fsh_rt_free; NULL when the string
// holds a NUL, which C would take for its end.
char *fsh_rt_str_cstring(fsh_str *s) {
  FSH_OPEN(s);
  if (memchr(s->bytes, 0, s->length)) return NULL;
  char *c = fsh_rt_alloc(s->length + 1);
  memcpy(c, s->bytes, s->length);
  c[s->length] = 0;
  return c;
}

// A string of n bytes of UTF-8, decoded as the web's TextDecoder does: each byte that can't
// start a sequence, and each longest start of one that is cut short or broken, becomes U+FFFD.
static fsh_str *fsh_from_utf8(const unsigned char *p, size_t n) {
  if (n <= FSH_SMALL) {
    size_t ascii = 0;
    while (ascii < n && p[ascii] < 0x80) ascii++;
    if (ascii == n) return fsh_small_of((const char *)p, n);
  }
  fsh_str *s = fsh_str_new(n * 3);
  unsigned char *at = (unsigned char *)s->own;
  for (size_t i = 0; i < n;) {
    unsigned char b = p[i];
    int need = b < 0x80 ? 0 : b >= 0xC2 && b <= 0xDF ? 1 : b >= 0xE0 && b <= 0xEF ? 2 : b >= 0xF0 && b <= 0xF4 ? 3 : -1;
    // The second byte's range rules out overlong forms, surrogates and what is past U+10FFFF.
    unsigned char low = b == 0xE0 ? 0xA0 : b == 0xF0 ? 0x90 : 0x80, high = b == 0xED ? 0x9F : b == 0xF4 ? 0x8F : 0xBF;
    int k = 1;
    while (need > 0 && k <= need && i + k < n && p[i + k] >= (k == 1 ? low : 0x80) && p[i + k] <= (k == 1 ? high : 0xBF)) k++;
    if (need >= 0 && k > need) {
      memcpy(at, p + i, need + 1);
      at += need + 1;
      i += need + 1;
    } else {
      *at++ = 0xEF;
      *at++ = 0xBF;
      *at++ = 0xBD;
      i += need < 0 ? 1 : k;
    }
  }
  s->length = at - (unsigned char *)s->own;
  return fsh_str_done(s);
}

// A string of a C string's bytes up to its NUL.
fsh_str *fsh_rt_str_from_cstring(const char *c) {
  return fsh_from_utf8((const unsigned char *)c, strlen(c));
}

// 'new TextDecoder().decode(bytes)'.
// A leading byte order mark is dropped, as the web's decoder does by default.
fsh_str *fsh_rt_utf8_decode(fsh_array *bytes) {
  const unsigned char *p = (const unsigned char *)bytes->data;
  int bom = bytes->length >= 3 && p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF;
  return fsh_from_utf8(p + (bom ? 3 : 0), bytes->length - (bom ? 3 : 0));
}

// A shared Dyn's block: its count sits 16 bytes before the value, which keeps its alignment.
void *fsh_rt_dyn_alloc(int64_t size) {
  char *raw = fsh_rt_alloc(size + 16);
  *(int64_t *)raw = 1;
  return raw + 16;
}

void *fsh_rt_dyn_retain(char *p) {
  __atomic_add_fetch((int64_t *)(p - 16), 1, __ATOMIC_RELAXED);
  return p;
}

// Whether this was the last count, so the value is dropped and the block freed.
_Bool fsh_rt_dyn_release(char *p) {
  return __atomic_sub_fetch((int64_t *)(p - 16), 1, __ATOMIC_ACQ_REL) == 0;
}

void fsh_rt_dyn_free(char *p) {
  fsh_rt_free(p - 16);
}

// Milliseconds on the monotonic clock.
int64_t fsh_rt_now_ms(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return fsh_sim_now_ns / 1000000;
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

// The time now as an HTTP Date header writes it, like "Sun, 06 Nov 1994 08:49:37 GMT". Every
// response a server writes carries one, so each thread formats it once a second and keeps it.
static _Thread_local time_t fsh_date_second = -1;
static _Thread_local char fsh_date_text[64];

fsh_str *fsh_rt_http_date(void) {
  fsh_sim_init();
  time_t now = FSH_VIRTUAL ? (time_t)(FSH_SIM_EPOCH_MS / 1000 + fsh_sim_now_ns / 1000000000) : time(NULL);
  if (now != fsh_date_second) {
    struct tm at;
    gmtime_r(&now, &at);
    strftime(fsh_date_text, sizeof fsh_date_text, "%a, %d %b %Y %H:%M:%S GMT", &at);
    fsh_date_second = now;
  }
  return fsh_rt_str_from_cstring(fsh_date_text);
}

// 'new TextEncoder().encode(s)': its UTF-8 bytes, a lone surrogate becoming U+FFFD, whose
// encoding is as long.
void fsh_rt_utf8_encode(fsh_array *out, fsh_str *s) {
  FSH_OPEN(s);
  out->data = fsh_rt_array_alloc(s->length);
  out->length = out->capacity = s->length;
  if (!s->length) return;
  memcpy(out->data, s->bytes, s->length);
  unsigned char *p = (unsigned char *)out->data;
  for (int64_t i = 0; i + 2 < s->length; i++) {
    if (p[i] == 0xED && p[i + 1] >= 0xA0) {
      p[i] = 0xEF;
      p[i + 1] = 0xBF;
      p[i + 2] = 0xBD;
      i += 2;
    }
  }
}

// A number's decimal digits, written back from the end of text, with a minus when negative.
static char *fsh_decimal(uint64_t v, int negative, char *end) {
  char *at = end;
  do *--at = (char)('0' + v % 10); while ((v /= 10) != 0);
  if (negative) *--at = '-';
  return at;
}

fsh_str *fsh_rt_str_from_i64(int64_t v) {
  char text[24], *at = fsh_decimal(v < 0 ? 0 - (uint64_t)v : (uint64_t)v, v < 0, text + sizeof text);
  return fsh_str_of(at, text + sizeof text - at);
}

fsh_str *fsh_rt_str_from_u64(uint64_t v) {
  char text[24], *at = fsh_decimal(v, 0, text + sizeof text);
  return fsh_str_of(at, text + sizeof text - at);
}

static char *fsh_format(double x, int single, char *out) {
  if (isnan(x)) return strcpy(out, "NaN");
  if (isinf(x)) return strcpy(out, x < 0 ? "-Infinity" : "Infinity");
  if (x == 0) return strcpy(out, "0");
  char sci[40];
  for (int p = 1; p <= 17; p++) {
    snprintf(sci, sizeof sci, "%.*e", p - 1, x);
    if (single ? strtof(sci, NULL) == (float)x : strtod(sci, NULL) == x) break;
  }
  // sci is [-]d[.ddd]e(+|-)XX: gather the digits, without trailing zeros, and the exponent.
  char digits[24];
  int k = 0;
  const char *s = sci;
  int negative = *s == '-';
  if (negative) s++;
  for (; *s != 'e'; s++) if (*s != '.') digits[k++] = *s;
  while (k > 1 && digits[k - 1] == '0') k--;
  digits[k] = 0;
  int n = atoi(s + 1) + 1;
  char *o = out;
  if (negative) *o++ = '-';
  if (k <= n && n <= 21) {
    memcpy(o, digits, k);
    o += k;
    for (int i = k; i < n; i++) *o++ = '0';
  } else if (0 < n && n <= 21) {
    memcpy(o, digits, n);
    o += n;
    *o++ = '.';
    memcpy(o, digits + n, k - n);
    o += k - n;
  } else if (-6 < n && n <= 0) {
    *o++ = '0';
    *o++ = '.';
    for (int i = 0; i < -n; i++) *o++ = '0';
    memcpy(o, digits, k);
    o += k;
  } else {
    *o++ = digits[0];
    if (k > 1) {
      *o++ = '.';
      memcpy(o, digits + 1, k - 1);
      o += k - 1;
    }
    o += sprintf(o, "e%c%d", n - 1 < 0 ? '-' : '+', abs(n - 1));
  }
  *o = 0;
  return out;
}

// The bytes of JavaScript white space or a line terminator starting at p, or 0: what parseInt,
// parseFloat and Number skip.
static int64_t fsh_js_space(const unsigned char *p, int64_t n) {
  if (n >= 1 && (p[0] == ' ' || (p[0] >= '\t' && p[0] <= '\r'))) return 1;
  if (n >= 2 && p[0] == 0xC2 && p[1] == 0xA0) return 2;
  if (n < 3) return 0;
  if (p[0] == 0xE1 && p[1] == 0x9A && p[2] == 0x80) return 3;
  if (p[0] == 0xE2 && p[1] == 0x80 && (p[2] <= 0x8A || p[2] == 0xA8 || p[2] == 0xA9 || p[2] == 0xAF)) return 3;
  if (p[0] == 0xE2 && p[1] == 0x81 && p[2] == 0x9F) return 3;
  if (p[0] == 0xE3 && p[1] == 0x80 && p[2] == 0x80) return 3;
  if (p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF) return 3;
  return 0;
}

static int64_t fsh_js_skip(const unsigned char *p, int64_t n) {
  int64_t i = 0, w;
  while (i < n && (w = fsh_js_space(p + i, n - i)) > 0) i += w;
  return i;
}

static int fsh_digit(unsigned char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'z') return c - 'a' + 10;
  if (c >= 'A' && c <= 'Z') return c - 'A' + 10;
  return 99;
}

// JavaScript's parseInt, its NaN as a false result: white space, a sign, '0x' when the radix is
// 16 or not given (0), then the longest run of digits. A value past the i64 range is false too.
int fsh_rt_parse_int(fsh_str *s, int64_t radix, int64_t *out) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, i = fsh_js_skip(p, n);
  int negative = i < n && p[i] == '-';
  if (i < n && (p[i] == '-' || p[i] == '+')) i++;
  if (radix != 0 && (radix < 2 || radix > 36)) return 0;
  if ((radix == 0 || radix == 16) && i + 1 < n && p[i] == '0' && (p[i + 1] == 'x' || p[i + 1] == 'X')) {
    i += 2;
    radix = 16;
  }
  if (radix == 0) radix = 10;
  int64_t v = 0, start = i;
  for (; i < n && fsh_digit(p[i]) < radix; i++) {
    int64_t d = fsh_digit(p[i]);
    if (__builtin_mul_overflow(v, radix, &v) || (negative ? __builtin_sub_overflow(v, d, &v) : __builtin_add_overflow(v, d, &v))) return 0;
  }
  *out = v;
  return i > start;
}

// The length of the longest StrDecimalLiteral at p, without its sign: digits with an optional
// fraction, or a fraction alone, then an optional exponent, or 'Infinity'; 0 when there is none.
static int64_t fsh_js_decimal(const unsigned char *p, int64_t n) {
  if (n >= 8 && memcmp(p, "Infinity", 8) == 0) return 8;
  int64_t i = 0, digits = 0;
  while (i < n && p[i] >= '0' && p[i] <= '9') i++, digits++;
  if (i < n && p[i] == '.') {
    i++;
    while (i < n && p[i] >= '0' && p[i] <= '9') i++, digits++;
  }
  if (digits == 0) return 0;
  if (i < n && (p[i] == 'e' || p[i] == 'E')) {
    int64_t j = i + 1;
    if (j < n && (p[j] == '+' || p[j] == '-')) j++;
    if (j < n && p[j] >= '0' && p[j] <= '9') {
      while (j < n && p[j] >= '0' && p[j] <= '9') j++;
      i = j;
    }
  }
  return i;
}

// The double a decimal literal of 'length' bytes at p reads as, sign included.
static double fsh_js_strtod(const unsigned char *p, int64_t length) {
  int negative = length > 0 && p[0] == '-';
  int64_t sign = length > 0 && (p[0] == '-' || p[0] == '+');
  if (length - sign == 8 && memcmp(p + sign, "Infinity", 8) == 0) return negative ? -INFINITY : INFINITY;
  char *text = fsh_rt_alloc(length + 1);
  memcpy(text, p, length);
  text[length] = 0;
  double v = strtod(text, NULL);
  fsh_rt_free(text);
  return v;
}

// JavaScript's parseFloat, its NaN as a false result: white space, then the longest decimal
// literal with an optional sign.
int fsh_rt_parse_float(fsh_str *s, double *out) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, i = fsh_js_skip(p, n);
  int64_t sign = i < n && (p[i] == '-' || p[i] == '+');
  int64_t length = fsh_js_decimal(p + i + sign, n - i - sign);
  if (length == 0) return 0;
  *out = fsh_js_strtod(p + i, sign + length);
  return 1;
}

// JavaScript's Number of a string, its NaN as a false result: the whole string less white space
// at both ends is empty, giving 0, a '0x', '0o' or '0b' integer, or a decimal literal.
int fsh_rt_parse_number(fsh_str *s, double *out) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, i = fsh_js_skip(p, n);
  for (int64_t k = 1; n > i && k <= 3 && k <= n - i;) {
    if (fsh_js_space(p + n - k, k) == k) {
      n -= k;
      k = 1;
    } else k++;
  }
  if (i == n) {
    *out = 0;
    return 1;
  }
  if (n - i > 2 && p[i] == '0') {
    int radix = p[i + 1] == 'x' || p[i + 1] == 'X' ? 16 : p[i + 1] == 'o' || p[i + 1] == 'O' ? 8 : p[i + 1] == 'b' || p[i + 1] == 'B' ? 2 : 0;
    if (radix != 0) {
      // The top 64 bits, the last one also standing for any 1 below them, round once to a
      // double as an exact value would.
      int bits = radix == 16 ? 4 : radix == 8 ? 3 : 1, used = 0, sticky = 0;
      uint64_t top = 0;
      int64_t shift = 0;
      for (int64_t k = i + 2; k < n; k++) {
        int d = fsh_digit(p[k]);
        if (d >= radix) return 0;
        for (int b = bits - 1; b >= 0; b--) {
          int bit = (d >> b) & 1;
          if (used == 0 && bit == 0) continue;
          if (used < 64) {
            top = top << 1 | bit;
            used++;
          } else {
            shift++;
            sticky |= bit;
          }
        }
      }
      *out = ldexp((double)(top | (uint64_t)sticky), (int)(shift > 2000 ? 2000 : shift));
      return 1;
    }
  }
  int64_t sign = p[i] == '-' || p[i] == '+';
  int64_t length = fsh_js_decimal(p + i + sign, n - i - sign);
  if (length == 0 || length != n - i - sign) return 0;
  *out = fsh_js_strtod(p + i, n - i);
  return 1;
}

// A float as console.log prints one, which, unlike String(x), keeps the sign of -0.
char *fsh_rt_format_f64(double x, char *out) { return x == 0 && signbit(x) ? strcpy(out, "-0") : fsh_format(x, 0, out); }

fsh_str *fsh_rt_str_from_f64(double x);

// JavaScript's toFixed: the integer nearest x times 10 to the digits, the larger of two equally
// near, from x's exact decimal expansion, which printf gives; NaN and anything from 1e21 up
// print as they otherwise would.
fsh_str *fsh_rt_to_fixed(double x, int64_t f) {
  if (x != x || fabs(x) >= 1e21) return fsh_rt_str_from_f64(x);
  char exact[1200];
  snprintf(exact, sizeof exact, "%.1100f", fabs(x));
  int64_t whole = strchr(exact, '.') - exact;
  char *digits = fsh_rt_alloc(whole + f + 3);
  digits[0] = '0';
  memcpy(digits + 1, exact, whole);
  memcpy(digits + 1 + whole, exact + whole + 1, f);
  if (exact[whole + 1 + f] >= '5') {
    int64_t i = whole + f;
    for (; digits[i] == '9'; i--) digits[i] = '0';
    digits[i]++;
  }
  int64_t lead = digits[0] == '0' ? 1 : 0;
  char *out = fsh_rt_alloc(whole + f + 4);
  int64_t n = 0;
  if (x < 0) out[n++] = '-';
  memcpy(out + n, digits + lead, whole + 1 - lead);
  n += whole + 1 - lead;
  if (f > 0) {
    out[n++] = '.';
    memcpy(out + n, digits + 1 + whole, f);
    n += f;
  }
  fsh_str *s = fsh_str_of(out, n);
  fsh_rt_free(digits);
  fsh_rt_free(out);
  return s;
}

static int fsh_digits128(unsigned __int128 magnitude, int negative, char *out);

fsh_str *fsh_rt_int_to_fixed(__int128 v, int32_t is_signed, int64_t f) {
  char text[41];
  int negative = is_signed && v < 0;
  int n = fsh_digits128(negative ? -(unsigned __int128)v : (unsigned __int128)v, negative, text);
  fsh_str *s = fsh_str_new(n + (f > 0 ? f + 1 : 0));
  memcpy(s->own, text, n);
  if (f > 0) {
    s->own[n] = '.';
    memset(s->own + n + 1, '0', f);
  }
  return fsh_str_done(s);
}
fsh_str *fsh_rt_str_from_f32(float x);

// toString(radix) on an integer: its exact digits, as a bigint's.
fsh_str *fsh_rt_int_radix(__int128 v, int32_t is_signed, int64_t radix) {
  int negative = is_signed && v < 0;
  unsigned __int128 rest = negative ? -(unsigned __int128)v : (unsigned __int128)v;
  char text[130];
  int at = sizeof text;
  do {
    text[--at] = "0123456789abcdefghijklmnopqrstuvwxyz"[(int)(rest % (unsigned)radix)];
    rest /= (unsigned)radix;
  } while (rest);
  if (negative) text[--at] = '-';
  return fsh_str_of(text + at, sizeof text - at);
}

// The exponent of x read as an integer times 2 to it, as V8's Double::Exponent gives it.
static int fsh_double_exponent(double x) {
  uint64_t bits;
  memcpy(&bits, &x, sizeof bits);
  int biased = (int)((bits >> 52) & 0x7ff);
  return biased == 0 ? -1074 : biased - 1075;
}

// toString(radix) on a float, as V8's DoubleToRadixCString writes it: fraction digits only
// while they still tell doubles apart, rounded half to even, and integer digits past the
// double's precision written as zeros. Radix 10 is String(x).
fsh_str *fsh_rt_float_radix(double x, int32_t single, int64_t radix) {
  if (radix == 10) return single ? fsh_rt_str_from_f32((float)x) : fsh_rt_str_from_f64(x);
  if (x != x) return fsh_rt_str_from_cstring("NaN");
  if (isinf(x)) return fsh_rt_str_from_cstring(x < 0 ? "-Infinity" : "Infinity");
  static const char chars[] = "0123456789abcdefghijklmnopqrstuvwxyz";
  char buffer[2200];
  int integer_cursor = sizeof buffer / 2;
  int fraction_cursor = integer_cursor;
  int negative = x < 0;
  if (negative) x = -x;
  double integer = floor(x);
  double fraction = x - integer;
  double delta = 0.5 * (nextafter(x, INFINITY) - x);
  if (delta < nextafter(0.0, 1.0)) delta = nextafter(0.0, 1.0);
  if (fraction >= delta) {
    buffer[fraction_cursor++] = '.';
    do {
      fraction *= radix;
      delta *= radix;
      int digit = (int)fraction;
      buffer[fraction_cursor++] = chars[digit];
      fraction -= digit;
      if (fraction > 0.5 || (fraction == 0.5 && (digit & 1))) {
        if (fraction + delta > 1) {
          for (;;) {
            fraction_cursor--;
            if (fraction_cursor == (int)sizeof buffer / 2) {
              integer += 1;
              break;
            }
            char c = buffer[fraction_cursor];
            int last = c > '9' ? c - 'a' + 10 : c - '0';
            if (last + 1 < radix) {
              buffer[fraction_cursor++] = chars[last + 1];
              break;
            }
          }
          break;
        }
      }
    } while (fraction >= delta);
  }
  while (fsh_double_exponent(integer / radix) > 0) {
    integer /= radix;
    buffer[--integer_cursor] = '0';
  }
  do {
    double remainder = fmod(integer, (double)radix);
    buffer[--integer_cursor] = chars[(int)remainder];
    integer = (integer - remainder) / radix;
  } while (integer > 0);
  if (negative) buffer[--integer_cursor] = '-';
  return fsh_str_of(buffer + integer_cursor, fraction_cursor - integer_cursor);
}

char *fsh_rt_format_f32(float x, char *out) { return x == 0 && signbit(x) ? strcpy(out, "-0") : fsh_format(x, 1, out); }

fsh_str *fsh_rt_str_from_f64(double x) {
  char text[32];
  fsh_format(x, 0, text);
  return fsh_str_of(text, strlen(text));
}

fsh_str *fsh_rt_str_from_f32(float x) {
  char text[32];
  fsh_format(x, 1, text);
  return fsh_str_of(text, strlen(text));
}

// JSON text being written, in a buffer that doubles as it fills.
typedef struct fsh_json_out {
  char *bytes;
  int64_t length;
  int64_t room;
} fsh_json_out;

fsh_json_out *fsh_rt_json_new(void) {
  fsh_json_out *w = fsh_rt_alloc(sizeof(fsh_json_out));
  w->room = 64;
  w->length = 0;
  w->bytes = fsh_rt_alloc(w->room);
  return w;
}

void fsh_rt_json_raw(fsh_json_out *w, const char *p, int64_t n) {
  if (w->length + n > w->room) {
    int64_t room = w->room * 2;
    while (room < w->length + n) room *= 2;
    char *bytes = fsh_rt_alloc(room);
    memcpy(bytes, w->bytes, w->length);
    fsh_rt_free(w->bytes);
    w->bytes = bytes;
    w->room = room;
  }
  memcpy(w->bytes + w->length, p, n);
  w->length += n;
}

#ifdef __linux__
// A checked 128-bit multiply, which LLVM calls for and libgcc doesn't have: the product, wrapped,
// and whether it overflowed. Weak, so compiler-rt's own is the one used where that is linked.
__attribute__((weak)) __int128 __muloti4(__int128 a, __int128 b, int *overflow) {
  const __int128 lowest = (__int128)((unsigned __int128)1 << 127);
  const __int128 highest = ~lowest;
  __int128 product = (__int128)((unsigned __int128)a * (unsigned __int128)b);
  *overflow = 0;
  if (a == lowest) { *overflow = b != 0 && b != 1; return product; }
  if (b == lowest) { *overflow = a != 0 && a != 1; return product; }
  __int128 x = a < 0 ? -a : a;
  __int128 y = b < 0 ? -b : b;
  if (x < 2 || y < 2) return product;
  *overflow = (a < 0) == (b < 0) ? x > highest / y : x > lowest / -y;
  return product;
}
#endif

// A 128-bit integer's decimal digits, which printf can't write: its length in out, which holds 41.
static int fsh_digits128(unsigned __int128 magnitude, int negative, char *out) {
  char reversed[40];
  int n = 0;
  do {
    reversed[n++] = (char)('0' + (int)(magnitude % 10));
    magnitude /= 10;
  } while (magnitude);
  int length = 0;
  if (negative) out[length++] = '-';
  while (n) out[length++] = reversed[--n];
  out[length] = 0;
  return length;
}

static int fsh_i128_digits(__int128 v, char *out) {
  return fsh_digits128(v < 0 ? -(unsigned __int128)v : (unsigned __int128)v, v < 0, out);
}

char *fsh_rt_format_i128(__int128 v, char *out) { fsh_i128_digits(v, out); return out; }
char *fsh_rt_format_u128(unsigned __int128 v, char *out) { fsh_digits128(v, 0, out); return out; }

fsh_str *fsh_rt_str_from_i128(__int128 v) {
  char text[41];
  fsh_i128_digits(v, text);
  return fsh_rt_str_from_cstring(text);
}

fsh_str *fsh_rt_str_from_u128(unsigned __int128 v) {
  char text[41];
  fsh_digits128(v, 0, text);
  return fsh_rt_str_from_cstring(text);
}

// A bigint: immutable once made and shared by count. Its magnitude is 'length' 32-bit limbs,
// least significant first, with no zero limb on top; zero has none and is never negative.
typedef struct fsh_big {
  int64_t count;
  int32_t negative;
  int64_t length;
  uint32_t limbs[];
} fsh_big;

static fsh_big *fsh_big_new(int64_t length) {
  fsh_big *b = fsh_rt_alloc(sizeof(fsh_big) + (length ? length : 1) * sizeof(uint32_t));
  b->count = 1;
  b->negative = 0;
  b->length = length;
  memset(b->limbs, 0, (length ? length : 1) * sizeof(uint32_t));
  return b;
}

static fsh_big *fsh_big_trim(fsh_big *b, int negative) {
  while (b->length && !b->limbs[b->length - 1]) b->length--;
  b->negative = b->length ? negative : 0;
  return b;
}

// A count below zero marks a constant the compiler made, never counted or freed.
void fsh_rt_big_retain(fsh_big *b) {
  if (__atomic_load_n(&b->count, __ATOMIC_RELAXED) >= 0) __atomic_fetch_add(&b->count, 1, __ATOMIC_RELAXED);
}

void fsh_rt_big_release(fsh_big *b) {
  if (b && __atomic_load_n(&b->count, __ATOMIC_RELAXED) >= 0 && __atomic_sub_fetch(&b->count, 1, __ATOMIC_ACQ_REL) == 0) fsh_rt_free(b);
}

static _Noreturn void fsh_big_panic(const char *where, const char *reason) {
  fflush(NULL);
  fputs(where, stderr);
  fsh_rt_panic(reason);
}

fsh_big *fsh_rt_big_from_u128(unsigned __int128 magnitude, int32_t negative) {
  fsh_big *b = fsh_big_new(4);
  for (int i = 0; i < 4; i++) b->limbs[i] = (uint32_t)(magnitude >> (32 * i));
  return fsh_big_trim(b, negative);
}

fsh_big *fsh_rt_big_from_i128(__int128 v) {
  return fsh_rt_big_from_u128(v < 0 ? -(unsigned __int128)v : (unsigned __int128)v, v < 0);
}

static int fsh_mag_cmp(const fsh_big *a, const fsh_big *b) {
  if (a->length != b->length) return a->length < b->length ? -1 : 1;
  for (int64_t i = a->length; i-- > 0;) if (a->limbs[i] != b->limbs[i]) return a->limbs[i] < b->limbs[i] ? -1 : 1;
  return 0;
}

int32_t fsh_rt_big_compare(const fsh_big *a, const fsh_big *b) {
  if (a->negative != b->negative) return a->negative ? -1 : 1;
  int c = fsh_mag_cmp(a, b);
  return a->negative ? -c : c;
}

_Bool fsh_rt_big_equal(const fsh_big *a, const fsh_big *b) { return fsh_rt_big_compare(a, b) == 0; }

static fsh_big *fsh_mag_add(const fsh_big *a, const fsh_big *b, int negative) {
  if (a->length < b->length) return fsh_mag_add(b, a, negative);
  fsh_big *r = fsh_big_new(a->length + 1);
  uint64_t carry = 0;
  for (int64_t i = 0; i < a->length; i++) {
    uint64_t t = (uint64_t)a->limbs[i] + (i < b->length ? b->limbs[i] : 0) + carry;
    r->limbs[i] = (uint32_t)t;
    carry = t >> 32;
  }
  r->limbs[a->length] = (uint32_t)carry;
  return fsh_big_trim(r, negative);
}

// |a| - |b|, where |a| >= |b|.
static fsh_big *fsh_mag_sub(const fsh_big *a, const fsh_big *b, int negative) {
  fsh_big *r = fsh_big_new(a->length);
  int64_t borrow = 0;
  for (int64_t i = 0; i < a->length; i++) {
    int64_t t = (int64_t)a->limbs[i] - (i < b->length ? b->limbs[i] : 0) - borrow;
    borrow = t < 0;
    r->limbs[i] = (uint32_t)(t + (borrow ? ((int64_t)1 << 32) : 0));
  }
  return fsh_big_trim(r, negative);
}

// a + b, with b's sign flipped when flip is set.
static fsh_big *fsh_big_add(const fsh_big *a, const fsh_big *b, int flip) {
  int bn = b->length ? b->negative ^ flip : 0;
  if (a->negative == bn) return fsh_mag_add(a, b, a->negative);
  return fsh_mag_cmp(a, b) >= 0 ? fsh_mag_sub(a, b, a->negative) : fsh_mag_sub(b, a, bn);
}

fsh_big *fsh_rt_big_add(const fsh_big *a, const fsh_big *b) { return fsh_big_add(a, b, 0); }
fsh_big *fsh_rt_big_sub(const fsh_big *a, const fsh_big *b) { return fsh_big_add(a, b, 1); }

fsh_big *fsh_rt_big_mul(const fsh_big *a, const fsh_big *b) {
  fsh_big *r = fsh_big_new(a->length + b->length);
  for (int64_t i = 0; i < a->length; i++) {
    uint64_t carry = 0;
    for (int64_t j = 0; j < b->length; j++) {
      uint64_t t = (uint64_t)a->limbs[i] * b->limbs[j] + r->limbs[i + j] + carry;
      r->limbs[i + j] = (uint32_t)t;
      carry = t >> 32;
    }
    r->limbs[i + b->length] = (uint32_t)carry;
  }
  return fsh_big_trim(r, a->negative ^ b->negative);
}

// |a| divided by |b|, which isn't zero: the quotient and remainder magnitudes.
// ponytail: shift-and-subtract, O(n^2) per bit of the dividend; Knuth's algorithm D if bigint
// division ever shows up in a profile.
static void fsh_mag_divmod(const fsh_big *a, const fsh_big *b, fsh_big **quotient, fsh_big **remainder) {
  fsh_big *q = fsh_big_new(a->length), *r = fsh_big_new(b->length + 1);
  r->length = 0;
  if (b->length == 1) {
    uint64_t rest = 0;
    for (int64_t i = a->length; i-- > 0;) {
      uint64_t t = (rest << 32) | a->limbs[i];
      q->limbs[i] = (uint32_t)(t / b->limbs[0]);
      rest = t % b->limbs[0];
    }
    r->limbs[0] = (uint32_t)rest;
    r->length = 1;
  } else {
    for (int64_t bit = a->length * 32; bit-- > 0;) {
      // r = r * 2 + the dividend's next bit.
      uint32_t carry = (a->limbs[bit / 32] >> (bit % 32)) & 1;
      for (int64_t i = 0; i < r->length; i++) {
        uint32_t top = r->limbs[i] >> 31;
        r->limbs[i] = (r->limbs[i] << 1) | carry;
        carry = top;
      }
      if (carry) r->limbs[r->length++] = carry;
      if (fsh_mag_cmp(r, b) >= 0) {
        int64_t borrow = 0;
        for (int64_t i = 0; i < r->length; i++) {
          int64_t t = (int64_t)r->limbs[i] - (i < b->length ? b->limbs[i] : 0) - borrow;
          borrow = t < 0;
          r->limbs[i] = (uint32_t)(t + (borrow ? ((int64_t)1 << 32) : 0));
        }
        while (r->length && !r->limbs[r->length - 1]) r->length--;
        q->limbs[bit / 32] |= (uint32_t)1 << (bit % 32);
      }
    }
  }
  *quotient = q;
  *remainder = r;
}

// Division truncates and a remainder takes the dividend's sign, as JavaScript's do.
fsh_big *fsh_rt_big_div(const fsh_big *a, const fsh_big *b, int32_t remainder, const char *where) {
  if (!b->length) fsh_big_panic(where, "Division by zero\n");
  fsh_big *q, *r;
  fsh_mag_divmod(a, b, &q, &r);
  if (remainder) {
    fsh_rt_free(q);
    return fsh_big_trim(r, a->negative);
  }
  fsh_rt_free(r);
  return fsh_big_trim(q, a->negative ^ b->negative);
}

fsh_big *fsh_rt_big_neg(const fsh_big *a) {
  fsh_big *r = fsh_big_new(a->length);
  memcpy(r->limbs, a->limbs, a->length * sizeof(uint32_t));
  return fsh_big_trim(r, !a->negative);
}

// The most bits a bigint may hold, as V8 allows.
#define FSH_BIG_MOST_BITS ((uint64_t)1 << 30)

static _Noreturn void fsh_big_too_big(const char *where) { fsh_big_panic(where, "Maximum BigInt size exceeded\n"); }

// A count of bits from a bigint, past which no result could be held.
static uint64_t fsh_big_small(const fsh_big *n, const char *where) {
  if (n->length > 1 || (n->length && n->limbs[0] > FSH_BIG_MOST_BITS)) fsh_big_too_big(where);
  return n->length ? n->limbs[0] : 0;
}

// The bits a magnitude takes.
static uint64_t fsh_big_bits(const fsh_big *a) {
  if (!a->length) return 0;
  return (uint64_t)(a->length - 1) * 32 + (32 - __builtin_clz(a->limbs[a->length - 1]));
}

fsh_big *fsh_rt_big_pow(const fsh_big *a, const fsh_big *e, const char *where) {
  if (e->negative) fsh_big_panic(where, "Exponent must be non-negative\n");
  // Checked before anything is made, so a panic leaves nothing behind.
  uint64_t n = a->length > 1 || (a->length == 1 && a->limbs[0] > 1) ? fsh_big_small(e, where) : 0;
  // At least (bits - 1) * n + 1 bits, and about n * log2|a|, which a power past the limit is
  // refused on before any multiplying.
  if (n) {
    uint64_t bits = fsh_big_bits(a);
    double lead = a->limbs[a->length - 1] + (a->length > 1 ? a->limbs[a->length - 2] / 4294967296.0 : 0);
    double log2a = (a->length - 1) * 32.0 + log2(lead);
    if ((bits - 1) * n + 1 > FSH_BIG_MOST_BITS || (double)n * log2a > (double)FSH_BIG_MOST_BITS) fsh_big_too_big(where);
  }
  fsh_big *result = fsh_rt_big_from_u128(1, 0), *base = fsh_rt_big_neg(a);
  base->negative = a->negative;
  if (!(a->length == 1 && a->limbs[0] == 1) && a->length) {
    for (; n; n >>= 1) {
      if (n & 1) {
        fsh_big *next = fsh_rt_big_mul(result, base);
        fsh_rt_free(result);
        result = next;
      }
      if (n > 1) {
        fsh_big *squared = fsh_rt_big_mul(base, base);
        fsh_rt_free(base);
        base = squared;
      }
    }
  } else if (!a->length) {
    // 0n ** 0n is 1n; any other power of zero is zero.
    if (e->length) result->length = 0;
  } else if (a->negative && e->length && (e->limbs[0] & 1)) {
    result->negative = 1;
  }
  fsh_rt_free(base);
  return result;
}

// |a| shifted right by n bits; 'rounded' is set when any one bit shifted out was set.
static fsh_big *fsh_mag_shr(const fsh_big *a, uint64_t n, int *rounded) {
  int64_t whole = (int64_t)(n / 32), bits = (int64_t)(n % 32);
  *rounded = 0;
  for (int64_t i = 0; i < whole && i < a->length; i++) if (a->limbs[i]) *rounded = 1;
  if (bits && whole < a->length && (a->limbs[whole] & (((uint32_t)1 << bits) - 1))) *rounded = 1;
  int64_t length = a->length > whole ? a->length - whole : 0;
  fsh_big *r = fsh_big_new(length);
  for (int64_t i = 0; i < length; i++) {
    uint64_t pair = a->limbs[i + whole] | (i + whole + 1 < a->length ? (uint64_t)a->limbs[i + whole + 1] << 32 : 0);
    r->limbs[i] = (uint32_t)(pair >> bits);
  }
  return r;
}

// a << n, or a >> -n; a right shift floors, as JavaScript's does.
fsh_big *fsh_rt_big_shift(const fsh_big *a, const fsh_big *count, int32_t right, const char *where) {
  if (count->negative) right = !right;
  if (!a->length) return fsh_big_new(0);
  if (right) {
    uint64_t n = count->length > 1 ? UINT64_MAX : count->length ? count->limbs[0] : 0;
    int rounded;
    fsh_big *r = fsh_big_trim(fsh_mag_shr(a, n, &rounded), a->negative);
    if (!(a->negative && rounded)) return r;
    // A negative value that lost set bits floors one further down.
    fsh_big *one = fsh_rt_big_from_u128(1, 1), *floored = fsh_rt_big_add(r, one);
    fsh_rt_free(r);
    fsh_rt_free(one);
    return floored;
  }
  uint64_t n = fsh_big_small(count, where);
  if (fsh_big_bits(a) + n > FSH_BIG_MOST_BITS) fsh_big_too_big(where);
  int64_t whole = (int64_t)(n / 32), bits = (int64_t)(n % 32);
  fsh_big *r = fsh_big_new(a->length + whole + 1);
  for (int64_t i = 0; i < a->length; i++) {
    uint64_t moved = (uint64_t)a->limbs[i] << bits;
    r->limbs[i + whole] |= (uint32_t)moved;
    r->limbs[i + whole + 1] |= (uint32_t)(moved >> 32);
  }
  return fsh_big_trim(r, a->negative);
}

// A value's two's complement in 'width' limbs, wide enough for any value in play.
static void fsh_big_twos(const fsh_big *a, uint32_t *out, int64_t width) {
  for (int64_t i = 0; i < width; i++) out[i] = i < a->length ? a->limbs[i] : 0;
  if (!a->negative) return;
  // -x is ~(x - 1).
  for (int64_t i = 0; i < width; i++) if (out[i]--) break;
  for (int64_t i = 0; i < width; i++) out[i] = ~out[i];
}

// &, | and ^ as op 0, 1 and 2, on two's complement of unbounded width.
fsh_big *fsh_rt_big_bitwise(const fsh_big *a, const fsh_big *b, int32_t op) {
  int64_t width = (a->length > b->length ? a->length : b->length) + 1;
  uint32_t *x = fsh_rt_alloc(width * sizeof(uint32_t)), *y = fsh_rt_alloc(width * sizeof(uint32_t));
  fsh_big_twos(a, x, width);
  fsh_big_twos(b, y, width);
  fsh_big *r = fsh_big_new(width);
  for (int64_t i = 0; i < width; i++) r->limbs[i] = op == 0 ? x[i] & y[i] : op == 1 ? x[i] | y[i] : x[i] ^ y[i];
  fsh_rt_free(x);
  fsh_rt_free(y);
  int negative = r->limbs[width - 1] >> 31;
  if (negative) {
    for (int64_t i = 0; i < width; i++) r->limbs[i] = ~r->limbs[i];
    for (int64_t i = 0; i < width; i++) if (++r->limbs[i]) break;
  }
  return fsh_big_trim(r, negative);
}

// BigInt.asUintN and BigInt.asIntN: the low 'bits' bits of a's two's complement, read as unsigned
// or, when 'is_signed', with the top one as the sign. A count outside 0 to 2^53 - 1 is
// JavaScript's RangeError.
fsh_big *fsh_rt_big_as_n(fsh_big *a, int64_t bits, int32_t is_signed, const char *where) {
  if (bits < 0 || bits > 9007199254740991LL) fsh_big_panic(where, "Invalid value: not (convertible to) a safe integer\n");
  if (bits == 0) return fsh_big_new(0);
  // A value that already fits is itself, however many bits are asked for.
  if ((is_signed || !a->negative) && fsh_big_bits(a) < (uint64_t)bits + (is_signed ? 0 : 1)) {
    fsh_rt_big_retain(a);
    return a;
  }
  if ((uint64_t)bits > FSH_BIG_MOST_BITS) fsh_big_too_big(where);
  int64_t width = (bits + 31) / 32;
  uint32_t top = bits % 32 ? ((uint32_t)1 << (bits % 32)) - 1 : UINT32_MAX;
  fsh_big *r = fsh_big_new(width);
  fsh_big_twos(a, r->limbs, width);
  r->limbs[width - 1] &= top;
  int negative = 0;
  if (is_signed && (r->limbs[width - 1] >> ((bits - 1) % 32)) & 1) {
    // With the sign bit set the value is r - 2^bits, whose magnitude is r negated in 'bits' bits.
    for (int64_t i = 0; i < width; i++) r->limbs[i] = ~r->limbs[i];
    for (int64_t i = 0; i < width; i++) if (++r->limbs[i]) break;
    r->limbs[width - 1] &= top;
    negative = 1;
  }
  return fsh_big_trim(r, negative);
}

// ~a is -a - 1.
fsh_big *fsh_rt_big_not(const fsh_big *a) {
  fsh_big *one = fsh_rt_big_from_u128(1, 0), *r = fsh_big_add(one, a, 0);
  fsh_rt_free(one);
  r->negative = r->length ? !r->negative : 0;
  return r;
}

// The value's digits in a radix from 2 to 36, a '-' first when it is negative.
fsh_str *fsh_rt_big_text(const fsh_big *a, int64_t radix) {
  int64_t room = a->length * 32 + 2;
  char *digits = fsh_rt_alloc(room + 1);
  int64_t at = room;
  digits[at] = 0;
  fsh_big *rest = fsh_big_new(a->length);
  memcpy(rest->limbs, a->limbs, a->length * sizeof(uint32_t));
  do {
    uint64_t r = 0;
    for (int64_t i = rest->length; i-- > 0;) {
      uint64_t t = (r << 32) | rest->limbs[i];
      rest->limbs[i] = (uint32_t)(t / radix);
      r = t % radix;
    }
    while (rest->length && !rest->limbs[rest->length - 1]) rest->length--;
    digits[--at] = "0123456789abcdefghijklmnopqrstuvwxyz"[r];
  } while (rest->length);
  if (a->negative) digits[--at] = '-';
  fsh_rt_free(rest);
  fsh_str *s = fsh_rt_str_from_cstring(digits + at);
  fsh_rt_free(digits);
  return s;
}

// toString(radix), with JavaScript's RangeError for a radix it has no digits for.
fsh_str *fsh_rt_big_to_string(const fsh_big *a, int64_t radix, const char *where) {
  if (radix < 2 || radix > 36) fsh_big_panic(where, "toString() radix must be between 2 and 36\n");
  return fsh_rt_big_text(a, radix);
}

// The low 128 bits of the value's two's complement, which 'as' truncates to its type.
unsigned __int128 fsh_rt_big_low(const fsh_big *a) {
  unsigned __int128 v = 0;
  for (int64_t i = 0; i < 4 && i < a->length; i++) v |= (unsigned __int128)a->limbs[i] << (32 * i);
  return a->negative ? 0 - v : v;
}

// The nearest double, as Number(x) gives.
double fsh_rt_big_f64(const fsh_big *a) {
  fsh_str *text = fsh_rt_big_text(a, 10);
  FSH_OPEN(text);
  double x = fsh_js_strtod((const unsigned char *)text->bytes, text->length);
  fsh_rt_str_release(text);
  return x;
}

void fsh_rt_json_i128(fsh_json_out *w, __int128 v) {
  char text[41];
  fsh_rt_json_raw(w, text, fsh_i128_digits(v, text));
}

void fsh_rt_json_u128(fsh_json_out *w, unsigned __int128 v) {
  char text[41];
  fsh_rt_json_raw(w, text, fsh_digits128(v, 0, text));
}

void fsh_rt_json_i64(fsh_json_out *w, int64_t v) {
  char text[24];
  fsh_rt_json_raw(w, text, snprintf(text, sizeof text, "%lld", (long long)v));
}

void fsh_rt_json_u64(fsh_json_out *w, uint64_t v) {
  char text[24];
  fsh_rt_json_raw(w, text, snprintf(text, sizeof text, "%llu", (unsigned long long)v));
}

// JSON has no NaN or infinities, which JavaScript writes as null.
void fsh_rt_json_f64(fsh_json_out *w, double x, int32_t single) {
  if (isnan(x) || isinf(x)) {
    fsh_rt_json_raw(w, "null", 4);
    return;
  }
  char text[32];
  fsh_format(x, single, text);
  fsh_rt_json_raw(w, text, strlen(text));
}

// A string as JSON.stringify writes it: quotes, backslashes and control characters escaped, and
// a lone surrogate as its escape of four hex digits, so the text is well-formed UTF-8.
void fsh_rt_json_string(fsh_json_out *w, fsh_str *s) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t n = s->length, from = 0, i = 0;
  fsh_rt_json_raw(w, "\"", 1);
  while (i < n) {
    unsigned char c = p[i];
    char hex[8];
    const char *escape = NULL;
    int64_t width = 1;
    if (c == '"') escape = "\\\"";
    else if (c == '\\') escape = "\\\\";
    else if (c == '\b') escape = "\\b";
    else if (c == '\f') escape = "\\f";
    else if (c == '\n') escape = "\\n";
    else if (c == '\r') escape = "\\r";
    else if (c == '\t') escape = "\\t";
    else if (c < 0x20) {
      snprintf(hex, sizeof hex, "\\" "u%04x", c);
      escape = hex;
    } else if (i + 2 < n && (fsh_high_at(p + i) || fsh_low_at(p + i))) {
      snprintf(hex, sizeof hex, "\\" "u%04x", fsh_three(p + i));
      escape = hex;
      width = 3;
    }
    if (!escape) {
      i++;
      continue;
    }
    fsh_rt_json_raw(w, (const char *)p + from, i - from);
    fsh_rt_json_raw(w, escape, strlen(escape));
    i += width;
    from = i;
  }
  fsh_rt_json_raw(w, (const char *)p + from, n - from);
  fsh_rt_json_raw(w, "\"", 1);
}

fsh_str *fsh_rt_json_done(fsh_json_out *w) {
  fsh_str *s = fsh_str_of(w->bytes, w->length);
  fsh_rt_free(w->bytes);
  fsh_rt_free(w);
  return s;
}

// JSON text being read: where it is, how deep in arrays and objects, the path to the value
// being read, as an error names it, and the error, kept from the attempt that read furthest
// when a union tries its members in turn.
typedef struct fsh_json_in {
  const unsigned char *p;
  char small[8];
  int64_t n, at, depth;
  char *path;
  int64_t path_length, path_room;
  char *error;
  int64_t error_at;
  int32_t weak;
} fsh_json_in;

// ponytail: a fixed nesting limit keeps hostile input from overflowing the stack; make it an
// option if real data nests deeper
#define FSH_JSON_DEPTH 512

fsh_json_in *fsh_rt_json_in(fsh_str *s) {
  fsh_json_in *r = fsh_rt_alloc(sizeof(fsh_json_in));
  // A small string's view ends with this call, so the reader keeps its own copy of the bytes.
  FSH_OPEN(s);
  if (s == &s_view.s) memcpy(r->small, s_view.own, sizeof r->small);
  r->p = s == &s_view.s ? (const unsigned char *)r->small : (const unsigned char *)s->bytes;
  r->n = s->length;
  r->at = 0;
  r->depth = 0;
  r->path_room = 64;
  r->path = fsh_rt_alloc(r->path_room);
  r->path[0] = '$';
  r->path_length = 1;
  r->error = NULL;
  r->error_at = -1;
  r->weak = 0;
  return r;
}

// The error's message, or NULL when there was none, with the reader freed.
fsh_str *fsh_rt_json_close(fsh_json_in *r) {
  fsh_str *message = r->error ? fsh_str_of(r->error, strlen(r->error)) : NULL;
  fsh_rt_free(r->error);
  fsh_rt_free(r->path);
  fsh_rt_free(r);
  return message;
}

static void fsh_json_path(fsh_json_in *r, const char *p, int64_t n) {
  if (r->path_length + n > r->path_room) {
    int64_t room = r->path_room * 2;
    while (room < r->path_length + n) room *= 2;
    char *path = fsh_rt_alloc(room);
    memcpy(path, r->path, r->path_length);
    fsh_rt_free(r->path);
    r->path = path;
    r->path_room = room;
  }
  memcpy(r->path + r->path_length, p, n);
  r->path_length += n;
}

// The path's length before a field's name or an element's index goes on it, to go back to.
int64_t fsh_rt_json_field_path(fsh_json_in *r, fsh_str *key) {
  FSH_OPEN(key);
  int64_t mark = r->path_length;
  fsh_json_path(r, ".", 1);
  fsh_json_path(r, key->bytes, key->length);
  return mark;
}

int64_t fsh_rt_json_index_path(fsh_json_in *r, int64_t i) {
  int64_t mark = r->path_length;
  char text[24];
  fsh_json_path(r, text, snprintf(text, sizeof text, "[%lld]", (long long)i));
  return mark;
}

void fsh_rt_json_back(fsh_json_in *r, int64_t mark) {
  r->path_length = mark;
}

// Where reading is, so a union may try another member from the same place.
void fsh_rt_json_save(fsh_json_in *r, int64_t *mark) {
  mark[0] = r->at;
  mark[1] = r->path_length;
  mark[2] = r->depth;
}

void fsh_rt_json_restore(fsh_json_in *r, int64_t *mark) {
  r->at = mark[0];
  r->path_length = mark[1];
  r->depth = mark[2];
}

// Drops the errors of a union's members once one of them was read.
void fsh_rt_json_forget(fsh_json_in *r) {
  fsh_rt_free(r->error);
  r->error = NULL;
  r->error_at = -1;
}

// Keeps an error made at the reading position, unless one from further on is kept. A weak
// error, a value of another kind than wanted, gives way to another at the same place.
static int32_t fsh_json_kept(fsh_json_in *r, char *message, int32_t weak) {
  if (!r->error || r->at > r->error_at || (r->at == r->error_at && r->weak && !weak)) {
    fsh_rt_free(r->error);
    r->error = message;
    r->error_at = r->at;
    r->weak = weak;
  } else fsh_rt_free(message);
  return 0;
}

static int32_t fsh_json_error(fsh_json_in *r, char *message) {
  return fsh_json_kept(r, message, 0);
}

// Text that isn't JSON, in JavaScript's words.
static int32_t fsh_json_syntax(fsh_json_in *r) {
  char *message = fsh_rt_alloc(96);
  if (r->at >= r->n) snprintf(message, 96, "Unexpected end of JSON input");
  else {
    unsigned char c = r->p[r->at];
    int64_t width = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (r->at + width > r->n) width = r->n - r->at;
    snprintf(message, 96, "Unexpected token %.*s in JSON at position %lld", (int)width, (const char *)r->p + r->at, (long long)r->at);
  }
  return fsh_json_error(r, message);
}

static int32_t fsh_json_expected(fsh_json_in *r, const char *what, int32_t weak) {
  int64_t size = strlen(what) + r->path_length + 16;
  char *message = fsh_rt_alloc(size);
  snprintf(message, size, "expected %s at %.*s", what, (int)r->path_length, r->path);
  return fsh_json_kept(r, message, weak);
}

// A value of the wrong shape, with where it sits.
int32_t fsh_rt_json_expected(fsh_json_in *r, const char *what) {
  return fsh_json_expected(r, what, 0);
}

// A value of another kind, or another literal, than the one wanted.
int32_t fsh_rt_json_unlike(fsh_json_in *r, const char *what) {
  return fsh_json_expected(r, what, 1);
}

int32_t fsh_rt_json_missing(fsh_json_in *r, const char *name) {
  int64_t size = strlen(name) + r->path_length + 24;
  char *message = fsh_rt_alloc(size);
  snprintf(message, size, "missing field '%s' at %.*s", name, (int)r->path_length, r->path);
  return fsh_json_error(r, message);
}

static void fsh_json_space(fsh_json_in *r) {
  while (r->at < r->n && (r->p[r->at] == ' ' || r->p[r->at] == '\t' || r->p[r->at] == '\n' || r->p[r->at] == '\r')) r->at++;
}

// The next byte after white space, or -1 at the end.
int32_t fsh_rt_json_peek(fsh_json_in *r) {
  fsh_json_space(r);
  return r->at < r->n ? r->p[r->at] : -1;
}

static int fsh_json_word(fsh_json_in *r, const char *word, int64_t n) {
  if (r->n - r->at < n || memcmp(r->p + r->at, word, n) != 0) return 0;
  r->at += n;
  return 1;
}

// A value of another kind than the one wanted is a wrong shape; anything else isn't JSON.
static int32_t fsh_json_wrong(fsh_json_in *r, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  int starts = c == '{' || c == '[' || c == '"' || c == '-' || (c >= '0' && c <= '9') || c == 't' || c == 'f' || c == 'n';
  return starts ? fsh_rt_json_unlike(r, what) : fsh_json_syntax(r);
}

// After every member of a union failed: when none got past the value's start, one error
// naming the union says more than the last member's.
void fsh_rt_json_settle(fsh_json_in *r, int64_t *mark, const char *what) {
  fsh_rt_json_restore(r, mark);
  fsh_rt_json_peek(r);
  if (!r->error || !r->weak || r->error_at != r->at) return;
  fsh_rt_free(r->error);
  r->error = NULL;
  fsh_json_expected(r, what, 1);
}

int32_t fsh_rt_json_null(fsh_json_in *r) {
  if (fsh_rt_json_peek(r) == 'n' && fsh_json_word(r, "null", 4)) return 1;
  return fsh_json_wrong(r, "null");
}

int32_t fsh_rt_json_bool(fsh_json_in *r, int32_t *out) {
  int32_t c = fsh_rt_json_peek(r);
  if (c == 't' && fsh_json_word(r, "true", 4)) return *out = 1;
  if (c == 'f' && fsh_json_word(r, "false", 5)) {
    *out = 0;
    return 1;
  }
  return fsh_json_wrong(r, "boolean");
}

static int fsh_json_digit(fsh_json_in *r, int64_t i) {
  return i < r->n && r->p[i] >= '0' && r->p[i] <= '9';
}

// The length of the number at the reading position, and whether it is written whole; 0 with
// bad set to where it stops being one.
static int64_t fsh_json_number(fsh_json_in *r, int *whole, int64_t *bad) {
  int64_t i = r->at;
  *whole = 1;
  if (i < r->n && r->p[i] == '-') i++;
  if (!fsh_json_digit(r, i)) return *bad = i, 0;
  if (r->p[i] == '0') i++;
  else
    while (fsh_json_digit(r, i)) i++;
  if (i < r->n && r->p[i] == '.') {
    i++;
    *whole = 0;
    if (!fsh_json_digit(r, i)) return *bad = i, 0;
    while (fsh_json_digit(r, i)) i++;
  }
  if (i < r->n && (r->p[i] == 'e' || r->p[i] == 'E')) {
    i++;
    *whole = 0;
    if (i < r->n && (r->p[i] == '+' || r->p[i] == '-')) i++;
    if (!fsh_json_digit(r, i)) return *bad = i, 0;
    while (fsh_json_digit(r, i)) i++;
  }
  return i - r->at;
}

// An integer of the given width: written whole, or as a whole number a double holds exactly,
// as JavaScript would read it.
int32_t fsh_rt_json_int(fsh_json_in *r, __int128 *out, int32_t bits, int32_t is_signed, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  if (c != '-' && !(c >= '0' && c <= '9')) return fsh_json_wrong(r, what);
  int whole;
  int64_t bad, length = fsh_json_number(r, &whole, &bad);
  if (length == 0) {
    r->at = bad;
    return fsh_json_syntax(r);
  }
  const unsigned char *p = r->p + r->at;
  int negative = p[0] == '-', over = 0;
  unsigned __int128 magnitude = 0, all = ~(unsigned __int128)0;
  if (whole) {
    for (int64_t i = negative; i < length; i++) {
      unsigned d = p[i] - '0';
      if (magnitude > (all - d) / 10) over = 1;
      else magnitude = magnitude * 10 + d;
    }
  } else {
    double x = fsh_js_strtod(p, length);
    if (x != floor(x) || fabs(x) > 9007199254740992.0) over = 1;
    else magnitude = (unsigned __int128)fabs(x);
  }
  unsigned __int128 one = 1, top = bits == 128 ? all : (one << bits) - 1;
  unsigned __int128 limit = is_signed ? (negative ? one << (bits - 1) : (one << (bits - 1)) - 1) : negative ? 0 : top;
  if (over || magnitude > limit) {
    int64_t size = strlen(what) + r->path_length + length + 32;
    char *message = fsh_rt_alloc(size);
    snprintf(message, size, "%.*s doesn't fit %s at %.*s", (int)length, (const char *)p, what, (int)r->path_length, r->path);
    return fsh_json_error(r, message);
  }
  *out = negative ? (__int128)(0 - magnitude) : (__int128)magnitude;
  r->at += length;
  return 1;
}

int32_t fsh_rt_json_float(fsh_json_in *r, double *out, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  if (c != '-' && !(c >= '0' && c <= '9')) return fsh_json_wrong(r, what);
  int whole;
  int64_t bad, length = fsh_json_number(r, &whole, &bad);
  if (length == 0) {
    r->at = bad;
    return fsh_json_syntax(r);
  }
  *out = fsh_js_strtod(r->p + r->at, length);
  r->at += length;
  return 1;
}

static int fsh_json_hex(fsh_json_in *r, int64_t i, uint32_t *out) {
  if (r->n - i < 4) return 0;
  uint32_t v = 0;
  for (int64_t k = i; k < i + 4; k++) {
    unsigned char c = r->p[k];
    int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
    if (d < 0) return 0;
    v = v * 16 + d;
  }
  *out = v;
  return 1;
}

// A string with its escapes decoded. An escaped pair of surrogates is one character, and a
// lone one stays a lone surrogate, as a JavaScript string may hold one.
int32_t fsh_rt_json_text(fsh_json_in *r, fsh_str **out, const char *what) {
  if (fsh_rt_json_peek(r) != '"') return fsh_json_wrong(r, what);
  // Decoding never lengthens a string, so its raw extent bounds the buffer: sizing it by the rest
  // of the input made a document of many short strings allocate quadratically.
  int64_t end = r->at + 1;
  while (end < r->n && r->p[end] != '"') end += r->p[end] == '\\' ? 2 : 1;
  char *bytes = fsh_rt_alloc((end < r->n ? end : r->n) - r->at + 1);
  int64_t length = 0, i = r->at + 1;
  for (;;) {
    if (i >= r->n) {
      r->at = i;
      fsh_rt_free(bytes);
      return fsh_json_syntax(r);
    }
    unsigned char c = r->p[i];
    if (c == '"') break;
    if (c < 0x20) {
      r->at = i;
      fsh_rt_free(bytes);
      return fsh_json_syntax(r);
    }
    if (c != '\\') {
      bytes[length++] = c;
      i++;
      continue;
    }
    unsigned char e = i + 1 < r->n ? r->p[i + 1] : 0;
    const char *simple = strchr("\"\\/bfnrt", e);
    if (e && simple) {
      bytes[length++] = "\"\\/\b\f\n\r\t"[simple - "\"\\/bfnrt"];
      i += 2;
      continue;
    }
    uint32_t code, low;
    if (e != 'u' || !fsh_json_hex(r, i + 2, &code)) {
      r->at = i + 1;
      fsh_rt_free(bytes);
      return fsh_json_syntax(r);
    }
    i += 6;
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < r->n && r->p[i] == '\\' && r->p[i + 1] == 'u' && fsh_json_hex(r, i + 2, &low) && low >= 0xDC00 && low <= 0xDFFF) {
      code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
      i += 6;
      bytes[length++] = 0xF0 | code >> 18;
      bytes[length++] = 0x80 | (code >> 12 & 0x3F);
      bytes[length++] = 0x80 | (code >> 6 & 0x3F);
      bytes[length++] = 0x80 | (code & 0x3F);
    } else length += fsh_put(bytes + length, code);
  }
  *out = fsh_str_of(bytes, length);
  fsh_rt_free(bytes);
  r->at = i + 1;
  return 1;
}

// Whether a string read is the given text, as a key or an enum member's name.
int32_t fsh_rt_json_same(fsh_str *s, const char *text, int64_t n) {
  FSH_OPEN(s);
  return s->length == n && memcmp(s->bytes, text, n) == 0;
}

// Opens an array or an object, the bracket given.
int32_t fsh_rt_json_open(fsh_json_in *r, int32_t open, const char *what) {
  if (fsh_rt_json_peek(r) != open) return fsh_json_wrong(r, what);
  if (r->depth >= FSH_JSON_DEPTH) {
    char *message = fsh_rt_alloc(64);
    snprintf(message, 64, "JSON nested more than %d deep at position %lld", FSH_JSON_DEPTH, (long long)r->at);
    return fsh_json_error(r, message);
  }
  r->depth++;
  r->at++;
  return 1;
}

// Whether another element or field follows, past its comma when it isn't the first: 1 when
// one does, 0 when the closing bracket, now passed, ends it, and -1 on text that isn't JSON.
int32_t fsh_rt_json_more(fsh_json_in *r, int32_t close, int32_t first) {
  int32_t c = fsh_rt_json_peek(r);
  if (c == close && first) {
    r->at++;
    r->depth--;
    return 0;
  }
  if (!first) {
    if (c == close) {
      r->at++;
      r->depth--;
      return 0;
    }
    if (c != ',') return fsh_json_syntax(r) - 1;
    r->at++;
    if (fsh_rt_json_peek(r) == close) return fsh_json_syntax(r) - 1;
  }
  return 1;
}

// An object's key, with the colon after it.
int32_t fsh_rt_json_key(fsh_json_in *r, fsh_str **out) {
  if (fsh_rt_json_peek(r) != '"') return fsh_json_syntax(r);
  if (!fsh_rt_json_text(r, out, "a key")) return 0;
  if (fsh_rt_json_peek(r) != ':') {
    fsh_rt_str_release(*out);
    return fsh_json_syntax(r);
  }
  r->at++;
  return 1;
}

// Passes over a value of any kind, as a key nothing reads is.
int32_t fsh_rt_json_skip(fsh_json_in *r) {
  int32_t c = fsh_rt_json_peek(r);
  if (c == '"') {
    fsh_str *s;
    if (!fsh_rt_json_text(r, &s, "a string")) return 0;
    fsh_rt_str_release(s);
    return 1;
  }
  if (c == '{' || c == '[') {
    int32_t close = c == '{' ? '}' : ']';
    if (!fsh_rt_json_open(r, c, "a value")) return 0;
    for (int32_t first = 1;; first = 0) {
      int32_t more = fsh_rt_json_more(r, close, first);
      if (more <= 0) return more + 1;
      if (c == '{') {
        fsh_str *key;
        if (!fsh_rt_json_key(r, &key)) return 0;
        fsh_rt_str_release(key);
      }
      if (!fsh_rt_json_skip(r)) return 0;
    }
  }
  if ((c == 't' && fsh_json_word(r, "true", 4)) || (c == 'f' && fsh_json_word(r, "false", 5)) || (c == 'n' && fsh_json_word(r, "null", 4))) return 1;
  if (c == '-' || (c >= '0' && c <= '9')) {
    int whole;
    int64_t bad, length = fsh_json_number(r, &whole, &bad);
    if (length == 0) {
      r->at = bad;
      return fsh_json_syntax(r);
    }
    r->at += length;
    return 1;
  }
  return fsh_json_syntax(r);
}

// Nothing but white space left after the value.
int32_t fsh_rt_json_end(fsh_json_in *r) {
  if (fsh_rt_json_peek(r) < 0) return 1;
  char *message = fsh_rt_alloc(96);
  snprintf(message, 96, "Unexpected non-whitespace character after JSON at position %lld", (long long)r->at);
  return fsh_json_error(r, message);
}

// The os module, over libc. Each string is written to a buffer of the calling thread's,
// which the Fish side copies at once.
static __thread char fsh_os_text[4096];

const char *fsh_rt_os_hostname(void) {
  if (gethostname(fsh_os_text, sizeof fsh_os_text) != 0) fsh_os_text[0] = 0;
  fsh_os_text[sizeof fsh_os_text - 1] = 0;
  return fsh_os_text;
}

// TMPDIR, TMP or TEMP, else /tmp, without a trailing slash.
const char *fsh_rt_os_tmpdir(void) {
  const char *names[] = {"TMPDIR", "TMP", "TEMP"};
  const char *dir = NULL;
  for (int i = 0; i < 3 && (!dir || !*dir); i++) dir = getenv(names[i]);
  if (!dir || !*dir) dir = "/tmp";
  snprintf(fsh_os_text, sizeof fsh_os_text, "%s", dir);
  size_t n = strlen(fsh_os_text);
  if (n > 1 && fsh_os_text[n - 1] == '/') fsh_os_text[n - 1] = 0;
  return fsh_os_text;
}

// HOME, else the user's entry in the password database.
const char *fsh_rt_os_homedir(void) {
  const char *home = getenv("HOME");
  if (home && *home) {
    snprintf(fsh_os_text, sizeof fsh_os_text, "%s", home);
    return fsh_os_text;
  }
  struct passwd entry, *found = NULL;
  char buffer[4096];
  fsh_os_text[0] = 0;
  if (getpwuid_r(getuid(), &entry, buffer, sizeof buffer, &found) == 0 && found) snprintf(fsh_os_text, sizeof fsh_os_text, "%s", found->pw_dir);
  return fsh_os_text;
}

const char *fsh_rt_os_platform(void) {
#ifdef __APPLE__
  return "darwin";
#else
  return "linux";
#endif
}

const char *fsh_rt_os_arch(void) {
#if defined(__aarch64__) || defined(__arm64__)
  return "arm64";
#else
  return "x64";
#endif
}

// The CPUs this process may run on, at least one.
int64_t fsh_rt_os_parallelism(void) {
#ifdef __linux__
  cpu_set_t set;
  if (sched_getaffinity(0, sizeof set, &set) == 0) {
    int n = CPU_COUNT(&set);
    if (n > 0) return n;
  }
#endif
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  return n > 0 ? n : 1;
}

// A stack overflow is reported as Rust reports one and ends the program as a panic does, with
// 101, where it would otherwise die of a bare SIGSEGV. Each thread that runs a program's code
// keeps an alternate stack for the handler, since the fault leaves none on its own, and the low
// end of its stack; a fault below that end is the overflow, and any other gets the action that
// was there before, and repeats as it would have.
#if defined(_WIN32) || defined(__wasi__)
static void fsh_stack_guard(const char *name) {}
#else
static _Thread_local uintptr_t fsh_stack_low = 0;
static _Thread_local const char *fsh_stack_name = NULL;
static struct sigaction fsh_stack_segv, fsh_stack_bus;
static pthread_once_t fsh_stack_once = PTHREAD_ONCE_INIT;

static void fsh_stack_fault(int sig, siginfo_t *info, void *context) {
  uintptr_t at = (uintptr_t)info->si_addr;
  // A frame larger than the guard page faults further below it, so the reach is generous.
  if (fsh_stack_low != 0 && at < fsh_stack_low + 4096 && at + (64 << 20) > fsh_stack_low) {
    fflush(stdout);
    char message[160];
    int n = snprintf(message, sizeof message, "\nthread '%s' has overflowed its stack\nfatal runtime error: stack overflow\n", fsh_stack_name);
    ssize_t written = write(2, message, n > 0 && n < (int)sizeof message ? (size_t)n : 0);
    (void)written;
    _exit(101);
  }
  sigaction(sig, sig == SIGBUS ? &fsh_stack_bus : &fsh_stack_segv, NULL);
}

static void fsh_stack_start(void) {
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_sigaction = fsh_stack_fault;
  sigemptyset(&caught.sa_mask);
  caught.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigaction(SIGSEGV, &caught, &fsh_stack_segv);
  // macOS reports a guard page fault as SIGBUS.
  sigaction(SIGBUS, &caught, &fsh_stack_bus);
}

static void fsh_stack_guard(const char *name) {
  // A sanitizer reports overflows itself, and frees each thread's alternate stack as its own.
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
  (void)name;
  return;
#endif
#endif
  pthread_once(&fsh_stack_once, fsh_stack_start);
  stack_t alt;
  alt.ss_size = 64 << 10;
  alt.ss_sp = malloc(alt.ss_size);
  alt.ss_flags = 0;
  if (!alt.ss_sp || sigaltstack(&alt, NULL) != 0) return;
#ifdef __APPLE__
  pthread_t self = pthread_self();
  fsh_stack_low = (uintptr_t)pthread_get_stackaddr_np(self) - pthread_get_stacksize_np(self);
#else
  pthread_attr_t attr;
  void *low;
  size_t size;
  if (pthread_getattr_np(pthread_self(), &attr) != 0) return;
  if (pthread_attr_getstack(&attr, &low, &size) == 0) fsh_stack_low = (uintptr_t)low;
  pthread_attr_destroy(&attr);
#endif
  fsh_stack_name = name;
}
#endif

// The program's arguments, kept from main for process.argv, which holds the runtime's
// path, the script's, then the arguments; a Fish program is both, so its path comes twice.
static int32_t fsh_argc = 0;
static char **fsh_argv = NULL;
static char fsh_exe[PATH_MAX];

void fsh_rt_args(int32_t argc, char **argv) {
  fsh_stack_guard("main");
  fsh_argc = argc;
  fsh_argv = argv;
  char found[PATH_MAX];
  int ok = 0;
#ifdef __APPLE__
  uint32_t size = sizeof found;
  ok = _NSGetExecutablePath(found, &size) == 0;
#else
  ssize_t n = readlink("/proc/self/exe", found, sizeof found - 1);
  if (n > 0) {
    found[n] = 0;
    ok = 1;
  }
#endif
  if (!ok || !realpath(found, fsh_exe)) {
    if (!argc || !realpath(argv[0], fsh_exe)) snprintf(fsh_exe, sizeof fsh_exe, "%s", argc ? argv[0] : "");
  }
}

int64_t fsh_rt_argc(void) {
  return fsh_argc + 1;
}

const char *fsh_rt_arg(int64_t i) {
  return i < 2 ? fsh_exe : fsh_argv[i - 1];
}

// The working directory, in the calling thread's buffer, as path.resolve starts from it. One the
// system can't give, deleted or too long, is a panic.
const char *fsh_rt_cwd(void) {
  if (getcwd(fsh_os_text, sizeof fsh_os_text)) return fsh_os_text;
  char message[256];
  snprintf(message, sizeof message, "the working directory can't be read: %s\n", strerror(errno));
  fsh_rt_panic(message);
  return NULL;
}

// For process.chdir: 0, or -errno for the IoError.
int64_t fsh_rt_chdir(const char *path) {
  return chdir(path) == 0 ? 0 : -errno;
}

const char *fsh_rt_getenv(const char *name) {
  return getenv(name);
}

// The environment's entries as "NAME=value", in the order the OS keeps them. Nothing in Fish
// changes the environment, so environ stays as it was read.
int64_t fsh_rt_env_count(void) {
  extern char **environ;
  int64_t n = 0;
  while (environ[n]) n++;
  return n;
}

const char *fsh_rt_env_at(int64_t i) {
  extern char **environ;
  return environ[i];
}

// Date.now(): the wall clock's milliseconds since the Unix epoch.
int64_t fsh_rt_date_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return FSH_SIM_EPOCH_MS + fsh_sim_now_ns / 1000000;
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

// The host's local time minus UTC, in seconds, at a Unix time in seconds. Worked out from
// localtime_r's fields rather than tm_gmtoff, which Windows lacks.
int64_t fsh_rt_utc_offset(int64_t at) {
  time_t t = (time_t)at;
  struct tm l;
  if (!localtime_r(&t, &l)) return 0;
  // Howard Hinnant's days_from_civil.
  int64_t m = l.tm_mon + 1;
  int64_t y = (int64_t)l.tm_year + 1900 - (m <= 2);
  int64_t era = (y >= 0 ? y : y - 399) / 400;
  int64_t yoe = y - era * 400;
  int64_t doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + l.tm_mday - 1;
  int64_t days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
  return days * 86400 + l.tm_hour * 3600 + l.tm_min * 60 + l.tm_sec - at;
}

// The wall clock's nanoseconds since the Unix epoch, as OTLP writes a span's times.
int64_t fsh_rt_unix_nanos(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    int64_t base = FSH_SIM_EPOCH_MS * 1000000LL;
    return fsh_sim_now_ns > INT64_MAX - base ? INT64_MAX : base + fsh_sim_now_ns;
  }
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  return (int64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

// Fills count bytes from the OS's secure random source: arc4random_buf on macOS, which can't fail,
// and getrandom(2) on Linux, which blocks only until the pool is first seeded at boot.
void fsh_rt_random_fill(uint8_t *at, int64_t count) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    // Tasks on the blocking pool's threads draw from the one seeded stream too.
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&lock);
    while (count > 0) {
      uint64_t w = fsh_sim_next_u64(fsh_sim_user_rng);
      int64_t n = count < 8 ? count : 8;
      memcpy(at, &w, (size_t)n);
      at += n;
      count -= n;
    }
    pthread_mutex_unlock(&lock);
    return;
  }
#ifdef __APPLE__
  arc4random_buf(at, (size_t)count);
#elif defined(__wasi__)
  // WASI's random_get, which getentropy calls, takes at most 256 bytes at a time.
  while (count > 0) {
    int64_t n = count < 256 ? count : 256;
    if (getentropy(at, (size_t)n) != 0) fsh_rt_panic("the OS's secure random source failed\n");
    at += n;
    count -= n;
  }
#else
  while (count > 0) {
    ssize_t got = getrandom(at, (size_t)count, 0);
    if (got < 0) {
      if (errno == EINTR) continue;
      fsh_rt_panic("the OS's secure random source failed\n");
    }
    at += got;
    count -= got;
  }
#endif
}

static uint32_t fsh_rotl(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }
static uint32_t fsh_rotr(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

static void fsh_sha1_block(uint32_t *h, const uint8_t *p) {
  uint32_t w[80];
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
  for (int i = 16; i < 80; i++) w[i] = fsh_rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
  uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
  for (int i = 0; i < 80; i++) {
    uint32_t f, k;
    if (i < 20) f = (b & c) | (~b & d), k = 0x5A827999;
    else if (i < 40) f = b ^ c ^ d, k = 0x6ED9EBA1;
    else if (i < 60) f = (b & c) | (b & d) | (c & d), k = 0x8F1BBCDC;
    else f = b ^ c ^ d, k = 0xCA62C1D6;
    uint32_t t = fsh_rotl(a, 5) + f + e + k + w[i];
    e = d, d = c, c = fsh_rotl(b, 30), b = a, a = t;
  }
  h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e;
}

static const uint32_t fsh_sha256_k[64] = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static void fsh_sha256_block(uint32_t *h, const uint8_t *p) {
  uint32_t w[64];
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
  for (int i = 16; i < 64; i++) {
    uint32_t s0 = fsh_rotr(w[i - 15], 7) ^ fsh_rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
    uint32_t s1 = fsh_rotr(w[i - 2], 17) ^ fsh_rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
  for (int i = 0; i < 64; i++) {
    uint32_t t1 = hh + (fsh_rotr(e, 6) ^ fsh_rotr(e, 11) ^ fsh_rotr(e, 25)) + ((e & f) ^ (~e & g)) + fsh_sha256_k[i] + w[i];
    uint32_t t2 = (fsh_rotr(a, 2) ^ fsh_rotr(a, 13) ^ fsh_rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
    hh = g, g = f, f = e, e = d + t1, d = c, c = b, b = a, a = t1 + t2;
  }
  h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e, h[5] += f, h[6] += g, h[7] += hh;
}

// FIPS 180-4's SHA-1 (which 1, 20 bytes out) or SHA-256 (which 256, 32 bytes), taken in pieces:
// the state words, the bytes past the last whole block, and the length so far. Kept here rather
// than in OpenSSL so that hashing links nothing and can't fail.
typedef struct { uint32_t h[8]; uint8_t tail[64]; int64_t length; int64_t which; } fsh_sha_state;
_Static_assert(sizeof(fsh_sha_state) == 112, "std's Hash holds a SHA state in 112 bytes");

static void fsh_sha_start(fsh_sha_state *s, int64_t which) {
  static const uint32_t h256[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  static const uint32_t h1[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
  memset(s, 0, sizeof *s);
  if (which == 1) memcpy(s->h, h1, sizeof h1);
  else memcpy(s->h, h256, sizeof h256);
  s->which = which;
}

static void fsh_sha_feed(fsh_sha_state *s, const uint8_t *data, int64_t length) {
  void (*block)(uint32_t *, const uint8_t *) = s->which == 1 ? fsh_sha1_block : fsh_sha256_block;
  int64_t have = s->length % 64;
  s->length += length;
  if (have > 0) {
    int64_t take = 64 - have < length ? 64 - have : length;
    memcpy(s->tail + have, data, (size_t)take);
    data += take;
    length -= take;
    if (have + take < 64) return;
    block(s->h, s->tail);
  }
  for (; length >= 64; data += 64, length -= 64) block(s->h, data);
  memcpy(s->tail, data, (size_t)length);
}

static void fsh_sha_end(const fsh_sha_state *s, uint8_t *out) {
  uint32_t h[8];
  memcpy(h, s->h, sizeof h);
  void (*block)(uint32_t *, const uint8_t *) = s->which == 1 ? fsh_sha1_block : fsh_sha256_block;
  uint8_t tail[128] = {0};
  int64_t rest = s->length % 64;
  memcpy(tail, s->tail, (size_t)rest);
  tail[rest] = 0x80;
  int64_t end = rest < 56 ? 64 : 128;
  uint64_t bits = (uint64_t)s->length * 8;
  for (int i = 0; i < 8; i++) tail[end - 1 - i] = (uint8_t)(bits >> (8 * i));
  for (int64_t i = 0; i < end; i += 64) block(h, tail + i);
  int words = s->which == 1 ? 5 : 8;
  for (int i = 0; i < words; i++) {
    out[4 * i] = (uint8_t)(h[i] >> 24);
    out[4 * i + 1] = (uint8_t)(h[i] >> 16);
    out[4 * i + 2] = (uint8_t)(h[i] >> 8);
    out[4 * i + 3] = (uint8_t)h[i];
  }
}

void fsh_rt_sha(int64_t which, const uint8_t *data, int64_t length, uint8_t *out) {
  fsh_sha_state s;
  fsh_sha_start(&s, which);
  fsh_sha_feed(&s, data, length);
  fsh_sha_end(&s, out);
}

// The same, over a state std keeps as 112 bytes of its own, copied in and out since nothing
// aligns those bytes for the words.
void fsh_rt_sha_start(int64_t which, uint8_t *state) {
  fsh_sha_state s;
  fsh_sha_start(&s, which);
  memcpy(state, &s, sizeof s);
}

void fsh_rt_sha_feed(uint8_t *state, const uint8_t *data, int64_t length) {
  fsh_sha_state s;
  memcpy(&s, state, sizeof s);
  fsh_sha_feed(&s, data, length);
  memcpy(state, &s, sizeof s);
}

void fsh_rt_sha_end(const uint8_t *state, uint8_t *out) {
  fsh_sha_state s;
  memcpy(&s, state, sizeof s);
  fsh_sha_end(&s, out);
}

// Standard input, read on the blocking pool: a pipe, a terminal and a redirected file all read
// alike, and stdin's flags stay as they are, since a terminal shares them with the shell and
// O_NONBLOCK on it would break the shell after the program exits. Every reader takes from one
// buffer, so lines and whole-input reads interleave without losing bytes. The unread bytes are
// those from start to len.
static pthread_mutex_t fsh_stdin_lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *fsh_stdin_buf = NULL;
static size_t fsh_stdin_start = 0, fsh_stdin_len = 0, fsh_stdin_cap = 0;
static int fsh_stdin_eof = 0;

// Reads one more chunk onto the buffer; 0 once input has ended. An error reading ends it too.
static int fsh_stdin_fill(void) {
  if (fsh_stdin_eof) return 0;
  if (fsh_stdin_start > 0) {
    memmove(fsh_stdin_buf, fsh_stdin_buf + fsh_stdin_start, fsh_stdin_len - fsh_stdin_start);
    fsh_stdin_len -= fsh_stdin_start;
    fsh_stdin_start = 0;
  }
  if (fsh_stdin_cap - fsh_stdin_len < 65536) {
    fsh_stdin_cap = fsh_stdin_cap * 2 + 65536;
    fsh_stdin_buf = realloc(fsh_stdin_buf, fsh_stdin_cap);
    if (!fsh_stdin_buf) fsh_rt_panic("out of memory reading standard input\n");
  }
  for (;;) {
    ssize_t got = read(0, fsh_stdin_buf + fsh_stdin_len, fsh_stdin_cap - fsh_stdin_len);
    if (got < 0 && errno == EINTR) continue;
    // A stdin some other process left non-blocking: wait for it rather than spin.
    if (got < 0 && errno == EAGAIN) {
      struct pollfd p = { .fd = 0, .events = POLLIN };
      poll(&p, 1, -1);
      continue;
    }
    if (got <= 0) {
      fsh_stdin_eof = 1;
      return 0;
    }
    fsh_stdin_len += (size_t)got;
    return 1;
  }
}

// The next line's length with its newline, with whole 1 everything left, and with whole 2 what
// has arrived, waiting for a read when nothing has; -1 when nothing is left. Its bytes are copied
// to at and taken only when they fit in cap, so a caller whose buffer is too small asks again
// with one of the length given.
int64_t fsh_rt_stdin_take(uint8_t *at, int64_t cap, int64_t whole) {
  pthread_mutex_lock(&fsh_stdin_lock);
  size_t n = 0, seen = 0;
  for (;;) {
    if (whole == 2 && fsh_stdin_len > fsh_stdin_start) {
      n = fsh_stdin_len - fsh_stdin_start;
      break;
    }
    if (whole == 0) {
      uint8_t *from = fsh_stdin_buf + fsh_stdin_start;
      size_t left = fsh_stdin_len - fsh_stdin_start - seen;
      uint8_t *nl = left > 0 ? memchr(from + seen, '\n', left) : NULL;
      if (nl) {
        n = (size_t)(nl - from) + 1;
        break;
      }
      seen = fsh_stdin_len - fsh_stdin_start;
    }
    if (!fsh_stdin_fill()) {
      n = fsh_stdin_len - fsh_stdin_start;
      break;
    }
  }
  int64_t result = n == 0 ? -1 : (int64_t)n;
  if (n > 0 && (int64_t)n <= cap) {
    memcpy(at, fsh_stdin_buf + fsh_stdin_start, n);
    fsh_stdin_start += n;
  }
  pthread_mutex_unlock(&fsh_stdin_lock);
  return result;
}

// Math.random(): 53 random bits as a double in [0, 1), from words each thread reads in bulk.
static _Thread_local uint64_t fsh_random_words[64];
static _Thread_local int32_t fsh_random_left = 0;

double fsh_rt_math_random(void) {
  if (fsh_random_left == 0) {
    fsh_rt_random_fill((uint8_t *)fsh_random_words, sizeof fsh_random_words);
    fsh_random_left = 64;
  }
  return (double)(fsh_random_words[--fsh_random_left] >> 11) * 0x1.0p-53;
}

// performance.now(): milliseconds, with fractions, since the program started, from a clock that
// only goes forward.
static struct timespec fsh_started;

__attribute__((constructor)) static void fsh_start_clock(void) {
  clock_gettime(CLOCK_MONOTONIC, &fsh_started);
}

double fsh_rt_performance_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return (double)fsh_sim_now_ns / 1e6;
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (double)(t.tv_sec - fsh_started.tv_sec) * 1e3 + (double)(t.tv_nsec - fsh_started.tv_nsec) / 1e6;
}

// process.exit: output flushed and the process ended at once, so what is still
// alive isn't reported as leaked.
void fsh_rt_exit(int64_t code) {
  fflush(NULL);
  fsh_abandoned = 1;
  exit((int)code);
}

// A value to print as Node's util.inspect prints it: a tree codegen builds, laid out here by
// a port of Node's formatValue, reduceToSingleString and groupArrayElements, with its defaults:
// depth 2, a break length of 80, compact 3, 100 elements and 10000 characters at most.
enum { FSH_INSP_TEXT, FSH_INSP_STRING, FSH_INSP_OBJECT, FSH_INSP_ARRAY, FSH_INSP_MAP, FSH_INSP_SET, FSH_INSP_VARIANT };

typedef struct fsh_insp {
  int32_t kind;
  // A number's text, set once it is a number, as an array's grouping pads them to the right.
  int32_t numeric;
  // TEXT: what it prints as; STRING: its bytes, quoted where it isn't printed on its own;
  // OBJECT: a class's name, or empty; VARIANT: the member's name.
  char *text;
  int64_t length;
  // The fields' keys, for an OBJECT, and their lengths, as a dictionary's key may hold a NUL.
  char **keys;
  int64_t *lengths;
  // The parts: fields, elements, members, a Map's keys and values in turn, a member's values.
  struct fsh_insp **items;
  int64_t count, room;
  // An ARRAY's, Map's or Set's size, of which the first 100 are kept.
  int64_t size;
  // An Error's OBJECT, its text the bracketed header printed in place of its stack, and
  // what it is past the depth, its class's name bracketed.
  int32_t error;
  // An OBJECT whose bracketed keys are written as they are, unquoted and unescaped.
  int32_t shown;
  char *cut;
} fsh_insp;

static fsh_insp *fsh_insp_new(int32_t kind, const char *text, int64_t length) {
  fsh_insp *v = fsh_rt_alloc(sizeof(fsh_insp));
  memset(v, 0, sizeof *v);
  v->kind = kind;
  v->text = fsh_rt_alloc(length + 1);
  memcpy(v->text, text, length);
  v->text[length] = 0;
  v->length = length;
  return v;
}

static void fsh_insp_add_n(fsh_insp *v, fsh_insp *item, const char *key, int64_t n) {
  if (v->count == v->room) {
    int64_t room = v->room ? v->room * 2 : 4;
    fsh_insp **items = fsh_rt_alloc(room * sizeof(fsh_insp *));
    char **keys = fsh_rt_alloc(room * sizeof(char *));
    int64_t *lengths = fsh_rt_alloc(room * sizeof(int64_t));
    if (v->count) {
      memcpy(items, v->items, v->count * sizeof(fsh_insp *));
      memcpy(keys, v->keys, v->count * sizeof(char *));
      memcpy(lengths, v->lengths, v->count * sizeof(int64_t));
    }
    fsh_rt_free(v->items);
    fsh_rt_free(v->keys);
    fsh_rt_free(v->lengths);
    v->items = items;
    v->keys = keys;
    v->lengths = lengths;
    v->room = room;
  }
  v->items[v->count] = item;
  v->keys[v->count] = NULL;
  v->lengths[v->count] = 0;
  if (key) {
    v->keys[v->count] = fsh_rt_alloc(n + 1);
    memcpy(v->keys[v->count], key, n);
    v->keys[v->count][n] = 0;
    v->lengths[v->count] = n;
  }
  v->count++;
}

static void fsh_insp_add(fsh_insp *v, fsh_insp *item, const char *key) {
  fsh_insp_add_n(v, item, key, key ? (int64_t)strlen(key) : 0);
}

static void fsh_insp_free(fsh_insp *v) {
  for (int64_t i = 0; i < v->count; i++) {
    fsh_insp_free(v->items[i]);
    fsh_rt_free(v->keys[i]);
  }
  fsh_rt_free(v->items);
  fsh_rt_free(v->keys);
  fsh_rt_free(v->lengths);
  fsh_rt_free(v->text);
  fsh_rt_free(v->cut);
  fsh_rt_free(v);
}

fsh_insp *fsh_rt_insp_text(const char *text) {
  return fsh_insp_new(FSH_INSP_TEXT, text, strlen(text));
}

// A bigint as console.log shows one, its digits then 'n'.
fsh_insp *fsh_rt_insp_bigint(const struct fsh_big *n) {
  fsh_str *digits = fsh_rt_big_text(n, 10);
  FSH_OPEN(digits);
  char *text = fsh_rt_alloc(digits->length + 2);
  memcpy(text, digits->bytes, digits->length);
  text[digits->length] = 'n';
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, digits->length + 1);
  v->numeric = 1;
  fsh_rt_free(text);
  fsh_rt_str_release(digits);
  return v;
}

fsh_insp *fsh_rt_insp_i128(__int128 n) {
  char text[41];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, fsh_i128_digits(n, text));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_u128(unsigned __int128 n) {
  char text[41];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, fsh_digits128(n, 0, text));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_i64(int64_t n) {
  char text[24];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, snprintf(text, sizeof text, "%lld", (long long)n));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_u64(uint64_t n) {
  char text[24];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, snprintf(text, sizeof text, "%llu", (unsigned long long)n));
  v->numeric = 1;
  return v;
}

// A float as String(x) writes it, and -0 as -0.
fsh_insp *fsh_rt_insp_f64(double x, int32_t single) {
  char text[40];
  if (x == 0 && signbit(x)) strcpy(text, "-0");
  else fsh_format(x, single, text);
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, strlen(text));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_string(fsh_str *s) {
  FSH_OPEN(s);
  return fsh_insp_new(FSH_INSP_STRING, s->bytes, s->length);
}

// Text printed as it is, unquoted, which it takes over.
fsh_insp *fsh_rt_insp_raw(fsh_str *s) {
  FSH_OPEN(s);
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, s->bytes, s->length);
  fsh_rt_str_release(s);
  return v;
}

fsh_insp *fsh_rt_insp_object(const char *name) {
  return fsh_insp_new(FSH_INSP_OBJECT, name, strlen(name));
}

void fsh_rt_insp_field(fsh_insp *object, const char *key, fsh_insp *value) {
  fsh_insp_add(object, value, key);
}

// A dictionary's entry, its key known only at run time.
void fsh_rt_insp_entry(fsh_insp *object, fsh_str *key, fsh_insp *value) {
  FSH_OPEN(key);
  fsh_insp_add_n(object, value, key->bytes, key->length);
}

fsh_insp *fsh_rt_insp_list(int32_t kind, int64_t size) {
  fsh_insp *v = fsh_insp_new(kind, "", 0);
  v->size = size;
  return v;
}

// An element, member, key or value; those past the first 100 are dropped and
// counted as how many more there are.
void fsh_rt_insp_push(fsh_insp *list, fsh_insp *item) {
  int64_t limit = list->kind == FSH_INSP_MAP ? 200 : list->kind == FSH_INSP_VARIANT ? INT64_MAX : 100;
  if (list->count >= limit) fsh_insp_free(item);
  else fsh_insp_add(list, item, NULL);
}

// A list's elements moved onto the end of another, as a rest tuple's array joins its fixed elements.
void fsh_rt_insp_append(fsh_insp *list, fsh_insp *more) {
  list->size += more->size;
  for (int64_t i = 0; i < more->count; i++) fsh_rt_insp_push(list, more->items[i]);
  more->count = 0;
  fsh_insp_free(more);
}

// A Map or Set a class extending one embeds, printed under the class's name; the class's own
// fields follow its entries, keyed.
void fsh_rt_insp_named(fsh_insp *v, const char *name) {
  fsh_rt_free(v->text);
  v->length = strlen(name);
  v->text = fsh_rt_alloc(v->length + 1);
  memcpy(v->text, name, v->length + 1);
}

fsh_insp *fsh_rt_insp_variant(const char *name) {
  return fsh_insp_new(FSH_INSP_VARIANT, name, strlen(name));
}

// Text being built, NUL-terminated.
typedef struct {
  char *p;
  int64_t n, room;
} fsh_sb;

static void fsh_sb_put(fsh_sb *b, const char *p, int64_t n) {
  if (b->n + n + 1 > b->room) {
    int64_t room = b->room ? b->room * 2 : 64;
    while (room < b->n + n + 1) room *= 2;
    char *grown = fsh_rt_alloc(room);
    if (b->n) memcpy(grown, b->p, b->n);
    fsh_rt_free(b->p);
    b->p = grown;
    b->room = room;
  }
  memcpy(b->p + b->n, p, n);
  b->n += n;
  b->p[b->n] = 0;
}

static void fsh_sb_str(fsh_sb *b, const char *s) {
  fsh_sb_put(b, s, strlen(s));
}

static void fsh_sb_spaces(fsh_sb *b, int64_t n) {
  for (int64_t i = 0; i < n; i++) fsh_sb_put(b, " ", 1);
}

static char *fsh_sb_done(fsh_sb *b) {
  if (!b->p) fsh_sb_put(b, "", 0);
  return b->p;
}

// An ArrayBuffer: its first 100 bytes in hex, then its length.
fsh_insp *fsh_rt_insp_buffer(const uint8_t *data, int64_t length) {
  fsh_insp *v = fsh_rt_insp_object("ArrayBuffer");
  v->shown = 1;
  fsh_sb b = {0};
  fsh_sb_str(&b, "<");
  for (int64_t i = 0; i < length && i < 100; i++) {
    char hex[4];
    snprintf(hex, sizeof hex, i > 0 ? " %02x" : "%02x", data[i]);
    fsh_sb_str(&b, hex);
  }
  if (length > 100) {
    char more[64];
    snprintf(more, sizeof more, " ... %lld more byte%s", (long long)(length - 100), length > 101 ? "s" : "");
    fsh_sb_str(&b, more);
  }
  fsh_sb_str(&b, ">");
  char *contents = fsh_sb_done(&b);
  fsh_insp_add(v, fsh_rt_insp_text(contents), "[Uint8Contents]");
  fsh_rt_free(contents);
  fsh_insp_add(v, fsh_rt_insp_i64(length), "byteLength");
  return v;
}

// A Buffer at any depth: its first 50 bytes in hex, then how many more.
fsh_insp *fsh_rt_insp_node_buffer(const uint8_t *data, int64_t length) {
  fsh_sb b = {0};
  fsh_sb_str(&b, "<Buffer ");
  for (int64_t i = 0; i < length && i < 50; i++) {
    char hex[4];
    snprintf(hex, sizeof hex, i > 0 ? " %02x" : "%02x", data[i]);
    fsh_sb_str(&b, hex);
  }
  if (length > 50) {
    char more[64];
    snprintf(more, sizeof more, " ... %lld more byte%s", (long long)(length - 50), length > 51 ? "s" : "");
    fsh_sb_str(&b, more);
  }
  fsh_sb_str(&b, ">");
  char *text = fsh_sb_done(&b);
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, strlen(text));
  fsh_rt_free(text);
  return v;
}

// An Error with no stack lines: its name and message, the class's name when
// it differs and the error's name ends in Error, bracketed.
fsh_insp *fsh_rt_insp_error(const char *cls, fsh_str *name, fsh_str *message) {
  FSH_OPEN(name);
  FSH_OPEN(message);
  fsh_sb b = {0};
  fsh_sb_str(&b, "[");
  int64_t n = name->length;
  int differs = cls[0] && ((int64_t)strlen(cls) != n || memcmp(cls, name->bytes, n) != 0);
  int named = n >= 5 && memcmp(name->bytes + n - 5, "Error", 5) == 0;
  if (differs && named) {
    fsh_sb_str(&b, cls);
    // A class whose name holds the error's takes its place; any other is written before it.
    char *own = fsh_rt_alloc(n + 1);
    memcpy(own, name->bytes, n);
    own[n] = 0;
    if (!strstr(cls, own)) {
      fsh_sb_str(&b, " [");
      fsh_sb_put(&b, name->bytes, n);
      fsh_sb_str(&b, "]");
    }
    fsh_rt_free(own);
  } else fsh_sb_put(&b, name->bytes, n);
  // As V8's ErrorUtils::ToString: an empty name or message leaves the colon out.
  if (message->length > 0) {
    if (b.n > 1) fsh_sb_str(&b, ": ");
    fsh_sb_put(&b, message->bytes, message->length);
  }
  fsh_sb_str(&b, "]");
  fsh_insp *v = fsh_insp_new(FSH_INSP_OBJECT, b.p, b.n);
  fsh_rt_free(b.p);
  v->error = 1;
  fsh_sb cut = {0};
  fsh_sb_str(&cut, "[");
  if (cls[0]) fsh_sb_str(&cut, cls);
  else fsh_sb_put(&cut, name->bytes, n);
  fsh_sb_str(&cut, "]");
  v->cut = fsh_sb_done(&cut);
  return v;
}

// A UTF-8 text's length in UTF-16 units, as JavaScript counts a string, which the layout
// measures with.
static int64_t fsh_units(const char *p, int64_t n) {
  int64_t units = 0;
  for (int64_t i = 0; i < n; i++) {
    unsigned char c = p[i];
    if ((c & 0xC0) != 0x80) units += c >= 0xF0 ? 2 : 1;
  }
  return units;
}

static int64_t fsh_ulen(const char *s) {
  return fsh_units(s, strlen(s));
}

// The code point at p, moving p past it.
static uint32_t fsh_insp_cp(const unsigned char **p, const unsigned char *end) {
  const unsigned char *s = *p;
  uint32_t c = s[0];
  int n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
  if (s + n > end) n = end - s;
  if (n == 2) c = (c & 0x1F) << 6 | (s[1] & 0x3F);
  else if (n == 3) c = (c & 0x0F) << 12 | (s[1] & 0x3F) << 6 | (s[2] & 0x3F);
  else if (n == 4) c = (c & 0x07) << 18 | (s[1] & 0x3F) << 12 | (s[2] & 0x3F) << 6 | (s[3] & 0x3F);
  *p = s + n;
  return c;
}

// A string's code points, a lone surrogate's its own, in a block the caller frees: what the
// Unicode unit reads a string as.
uint32_t *fsh_rt_str_points(fsh_str *s, int64_t *n) {
  FSH_OPEN(s);
  uint32_t *points = fsh_rt_alloc((s->length + 1) * (int64_t)sizeof(uint32_t));
  const unsigned char *p = (const unsigned char *)s->bytes, *end = p + s->length;
  int64_t k = 0;
  while (p < end) points[k++] = fsh_insp_cp(&p, end);
  *n = k;
  return points;
}

// normalize's form, NULL for NFC: 0 NFC, 1 NFD, 2 NFKC, 3 NFKD. Any other panics, as JavaScript
// throws a RangeError for it.
int32_t fsh_rt_str_form(fsh_str *form, const char *at) {
  if (!form) return 0;
  FSH_OPEN(form);
  static const char *forms[] = { "NFC", "NFD", "NFKC", "NFKD" };
  for (int32_t i = 0; i < 4; i++) if ((int64_t)strlen(forms[i]) == form->length && memcmp(forms[i], form->bytes, form->length) == 0) return i;
  fsh_panic_at(at);
  fsh_rt_panic("The normalization form should be one of NFC, NFD, NFKC, NFKD.\n");
  return 0;
}

// isWellFormed: whether no lone surrogate is held.
int32_t fsh_rt_str_well_formed(fsh_str *s) {
  return !fsh_has_lone(s);
}

// toWellFormed: each lone surrogate replaced by U+FFFD.
fsh_str *fsh_rt_str_to_well_formed(fsh_str *s) {
  if (!fsh_has_lone(s)) {
    fsh_rt_str_retain(s);
    return s;
  }
  FSH_OPEN(s);
  char *out = fsh_rt_alloc(s->length + 1);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t n = 0;
  for (int64_t i = 0; i < s->length; i++) {
    if (p[i] == 0xED && i + 2 < s->length && p[i + 1] >= 0xA0) {
      memcpy(out + n, "\xEF\xBF\xBD", 3);
      n += 3;
      i += 2;
    } else out[n++] = (char)p[i];
  }
  fsh_str *made = fsh_str_of(out, n);
  fsh_rt_free(out);
  return made;
}

// Columns a text takes, by Node's tables for builds without ICU.
// ponytail: East Asian width from Node's fallback table, not ICU's; switch to ICU data if grouped
// arrays of wide text must line up as Node's ICU build lines them
static int64_t fsh_insp_width(const char *text) {
  const unsigned char *p = (const unsigned char *)text, *end = p + strlen(text);
  int64_t width = 0;
  while (p < end) {
    uint32_t c = fsh_insp_cp(&p, end);
    int full = c >= 0x1100 && (c <= 0x115f || c == 0x2329 || c == 0x232a || (c >= 0x2e80 && c <= 0x3247 && c != 0x303f) || (c >= 0x3250 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0xa4c6) || (c >= 0xa960 && c <= 0xa97c) || (c >= 0xac00 && c <= 0xd7a3) || (c >= 0xf900 && c <= 0xfaff) || (c >= 0xfe10 && c <= 0xfe19) || (c >= 0xfe30 && c <= 0xfe6b) || (c >= 0xff01 && c <= 0xff60) || (c >= 0xffe0 && c <= 0xffe6) || (c >= 0x1b000 && c <= 0x1b001) || (c >= 0x1f200 && c <= 0x1f251) || (c >= 0x1f300 && c <= 0x1f64f) || (c >= 0x20000 && c <= 0x3fffd));
    int zero = c <= 0x1F || (c >= 0x7F && c <= 0x9F) || (c >= 0x300 && c <= 0x36F) || (c >= 0x200B && c <= 0x200F) || (c >= 0x20D0 && c <= 0x20FF) || (c >= 0xFE00 && c <= 0xFE0F) || (c >= 0xFE20 && c <= 0xFE2F) || (c >= 0xE0100 && c <= 0xE01EF);
    width += full ? 2 : zero ? 0 : 1;
  }
  return width;
}

// Node's strEscape: single quotes unless the text holds one, then double quotes, then
// backticks; control characters, the quote and backslashes escaped, a lone surrogate by its hex.
static void fsh_insp_quote(fsh_sb *b, const char *p, int64_t n) {
  int quote = '\'';
  if (memchr(p, '\'', n)) {
    int doubles = memchr(p, '"', n) != NULL, ticks = memchr(p, 96, n) != NULL;
    int splice = 0;
    for (int64_t i = 0; i + 1 < n; i++) if (p[i] == '$' && p[i + 1] == '{') splice = 1;
    if (!doubles) quote = '"';
    else if (!ticks && !splice) quote = 96;
  }
  char q = (char)quote;
  fsh_sb_put(b, &q, 1);
  const unsigned char *s = (const unsigned char *)p;
  for (int64_t i = 0; i < n;) {
    unsigned char c = s[i];
    char escape[12];
    if (c == quote && quote == '\'') { fsh_sb_str(b, "\\'"); i++; continue; }
    if (c == '\\') { fsh_sb_str(b, "\\\\"); i++; continue; }
    if (c < 0x20 || c == 0x7F) {
      const char *named = c == '\b' ? "\\b" : c == '\t' ? "\\t" : c == '\n' ? "\\n" : c == '\f' ? "\\f" : c == '\r' ? "\\r" : NULL;
      if (named) fsh_sb_str(b, named);
      else {
        snprintf(escape, sizeof escape, "\\x%02X", c);
        fsh_sb_str(b, escape);
      }
      i++;
      continue;
    }
    // C1 controls, U+0080 to U+009F, are C2 80 to C2 9F in UTF-8.
    if (c == 0xC2 && i + 1 < n && s[i + 1] >= 0x80 && s[i + 1] <= 0x9F) {
      snprintf(escape, sizeof escape, "\\x%02X", s[i + 1]);
      fsh_sb_str(b, escape);
      i += 2;
      continue;
    }
    if (i + 2 < n && (fsh_high_at(s + i) || fsh_low_at(s + i))) {
      snprintf(escape, sizeof escape, "\\" "u%x", fsh_three(s + i));
      fsh_sb_str(b, escape);
      i += 3;
      continue;
    }
    fsh_sb_put(b, (const char *)s + i, 1);
    i++;
  }
  fsh_sb_put(b, &q, 1);
}

typedef struct {
  int64_t indent, depth;
  // Node's showHidden, which util.format's %o turns on: an array also shows its [length].
  int hidden;
} fsh_ictx;

static char *fsh_insp_value(fsh_ictx *c, fsh_insp *v, int64_t recurse);

// A string inside a value: quoted, cut past 10000 characters, and split after each line break
// when it is longer than the line has room for.
static char *fsh_insp_string(fsh_ictx *c, fsh_insp *v) {
  fsh_sb b = {0};
  int64_t units = fsh_units(v->text, v->length), n = v->length;
  int64_t remaining = 0;
  if (units > 10000) {
    remaining = units - 10000;
    int64_t seen = 0, i = 0;
    for (; i < v->length && seen < 10000; i++) {
      unsigned char ch = v->text[i];
      if ((ch & 0xC0) != 0x80) seen += ch >= 0xF0 ? 2 : 1;
    }
    while (i < v->length && ((unsigned char)v->text[i] & 0xC0) == 0x80) i++;
    n = i;
    units = 10000;
  }
  if (units > 16 && units > 80 - c->indent - 4) {
    int64_t from = 0;
    for (int64_t i = 0; i < n; i++) {
      if (v->text[i] != '\n' && i != n - 1) continue;
      if (from > 0) {
        fsh_sb_str(&b, " +\n");
        fsh_sb_spaces(&b, c->indent + 2);
      }
      fsh_insp_quote(&b, v->text + from, i + 1 - from);
      from = i + 1;
    }
  } else fsh_insp_quote(&b, v->text, n);
  if (remaining > 0) {
    char trailer[64];
    snprintf(trailer, sizeof trailer, "... %lld more character%s", (long long)remaining, remaining > 1 ? "s" : "");
    fsh_sb_str(&b, trailer);
  }
  return fsh_sb_done(&b);
}

static int fsh_insp_below(char **output, int64_t n, int64_t start) {
  int64_t total = n + start;
  if (total + n > 80) return 0;
  for (int64_t i = 0; i < n; i++) {
    total += fsh_ulen(output[i]);
    if (total > 80) return 0;
  }
  return 1;
}

// Node's groupArrayElements: short entries of a long array in aligned columns. Gives the
// number of lines written to grouped, or 0 when the entries stay as they are.
static int64_t fsh_insp_group(fsh_ictx *c, char **output, int64_t n, int more, int numeric, char **grouped) {
  int64_t length = more ? n - 1 : n;
  int64_t total = 0, max = 0;
  int64_t *widths = fsh_rt_alloc((length + 1) * sizeof(int64_t));
  for (int64_t i = 0; i < length; i++) {
    widths[i] = fsh_insp_width(output[i]);
    total += widths[i] + 2;
    if (max < widths[i]) max = widths[i];
  }
  int64_t actual = max + 2, lines = 0;
  if (actual * 3 + c->indent < 80 && ((double)total / actual > 5 || max <= 6)) {
    double bias = sqrt(actual - (double)total / n);
    double biased = fmax(actual - 3 - bias, 1);
    double ideal = floor(sqrt(2.5 * biased * length) / biased + 0.5);
    int64_t columns = (int64_t)ideal;
    int64_t fit = (80 - c->indent) / actual;
    if (fit < columns) columns = fit;
    // Node's limits: compact times four, and fifteen.
    if (12 < columns) columns = 12;
    if (columns > 1) {
      int64_t *widest = fsh_rt_alloc(columns * sizeof(int64_t));
      for (int64_t i = 0; i < columns; i++) {
        int64_t line = 0;
        for (int64_t j = i; j < length; j += columns)
          if (widths[j] > line) line = widths[j];
        widest[i] = line + 2;
      }
      for (int64_t i = 0; i < length; i += columns) {
        int64_t end = i + columns < length ? i + columns : length;
        fsh_sb b = {0};
        int64_t j = i;
        for (; j < end - 1; j++) {
          // Pads the entry and its comma to the column's width, in UTF-16 units as JavaScript pads.
          int64_t pad = widest[j - i] + fsh_ulen(output[j]) - widths[j] - (fsh_ulen(output[j]) + 2);
          if (numeric) fsh_sb_spaces(&b, pad);
          fsh_sb_str(&b, output[j]);
          fsh_sb_str(&b, ", ");
          if (!numeric) fsh_sb_spaces(&b, pad);
        }
        if (numeric) {
          int64_t pad = widest[j - i] + fsh_ulen(output[j]) - widths[j] - 2 - fsh_ulen(output[j]);
          fsh_sb_spaces(&b, pad);
        }
        fsh_sb_str(&b, output[j]);
        grouped[lines++] = fsh_sb_done(&b);
      }
      if (more) {
        size_t m = strlen(output[n - 1]);
        grouped[lines] = fsh_rt_alloc(m + 1);
        memcpy(grouped[lines++], output[n - 1], m + 1);
      }
      fsh_rt_free(widest);
    }
  }
  fsh_rt_free(widths);
  return lines;
}

// Node's reduceToSingleString: the entries on one line when they are few and short enough,
// else one to a line.
static char *fsh_insp_reduce(fsh_ictx *c, char **output, int64_t n, const char *open, const char *close, int array, int more, int numeric, int64_t recurse) {
  int64_t entries = n;
  char **lines = output;
  char **grouped = NULL;
  if (array && n > 6) {
    grouped = fsh_rt_alloc(n * sizeof(char *));
    int64_t made = fsh_insp_group(c, output, n, more, numeric, grouped);
    if (made > 0) {
      lines = grouped;
      n = made;
    }
  }
  fsh_sb b = {0};
  int done = 0;
  // A base of several lines, as an Error's header may be, never sits on one line with its parts.
  if (c->depth - recurse < 3 && entries == n && !strchr(open, '\n')) {
    int64_t start = n + c->indent + fsh_ulen(open) + 10;
    if (fsh_insp_below(lines, n, start)) {
      fsh_sb joined = {0};
      for (int64_t i = 0; i < n; i++) {
        if (i > 0) fsh_sb_str(&joined, ", ");
        fsh_sb_str(&joined, lines[i]);
      }
      char *text = fsh_sb_done(&joined);
      if (!strchr(text, '\n')) {
        fsh_sb_str(&b, open);
        fsh_sb_str(&b, " ");
        fsh_sb_str(&b, text);
        fsh_sb_str(&b, " ");
        fsh_sb_str(&b, close);
        done = 1;
      }
      fsh_rt_free(text);
    }
  }
  if (!done) {
    fsh_sb_str(&b, open);
    for (int64_t i = 0; i < n; i++) {
      if (i > 0) fsh_sb_str(&b, ",");
      fsh_sb_str(&b, "\n");
      fsh_sb_spaces(&b, c->indent + 2);
      fsh_sb_str(&b, lines[i]);
    }
    fsh_sb_str(&b, "\n");
    fsh_sb_spaces(&b, c->indent);
    fsh_sb_str(&b, close);
  }
  if (grouped && lines == grouped)
    for (int64_t i = 0; i < n; i++) fsh_rt_free(grouped[i]);
  fsh_rt_free(grouped);
  return fsh_sb_done(&b);
}

static int fsh_insp_identifier(const char *key) {
  if (!((key[0] >= 'a' && key[0] <= 'z') || (key[0] >= 'A' && key[0] <= 'Z') || key[0] == '_')) return 0;
  for (const char *p = key + 1; *p; p++)
    if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') || (*p >= '0' && *p <= '9') || *p == '_')) return 0;
  return 1;
}

static char *fsh_insp_copy(const char *s) {
  fsh_sb b = {0};
  fsh_sb_str(&b, s);
  return fsh_sb_done(&b);
}

// A text with each line after its first indented by indent spaces.
static char *fsh_insp_indented(const char *text, int64_t indent) {
  fsh_sb b = {0};
  for (const char *p = text; *p; p++) {
    fsh_sb_put(&b, p, 1);
    if (*p == '\n') fsh_sb_spaces(&b, indent);
  }
  return fsh_sb_done(&b);
}

// Node's formatValue and formatRaw for the kinds Fish values have.
static char *fsh_insp_value(fsh_ictx *c, fsh_insp *v, int64_t recurse) {
  if (v->kind == FSH_INSP_TEXT) return fsh_insp_copy(v->text);
  if (v->kind == FSH_INSP_STRING) return fsh_insp_string(c, v);
  if (v->kind == FSH_INSP_VARIANT) {
    // A data enum's member, as Fish prints one: its name, then its values.
    fsh_sb b = {0};
    fsh_sb_str(&b, v->text);
    if (v->count > 0) {
      fsh_sb_str(&b, "(");
      c->indent += 2;
      for (int64_t i = 0; i < v->count; i++) {
        if (i > 0) fsh_sb_str(&b, ", ");
        char *part = fsh_insp_value(c, v->items[i], recurse);
        fsh_sb_str(&b, part);
        fsh_rt_free(part);
      }
      c->indent -= 2;
      fsh_sb_str(&b, ")");
    }
    return fsh_sb_done(&b);
  }
  const char *close = v->kind == FSH_INSP_ARRAY ? "]" : "}";
  int64_t size = v->kind == FSH_INSP_OBJECT ? v->count : v->size;
  // A named Map's or Set's fields, after its entries.
  int64_t fields = 0;
  if (v->kind == FSH_INSP_MAP || v->kind == FSH_INSP_SET)
    while (fields < v->count && v->keys[v->count - 1 - fields]) fields++;
  // An Error with nothing to show beside its header is its header; past the depth, its class.
  // A header of several lines is indented to where it is written.
  if (v->error && size == 0) return fsh_insp_indented(v->text, c->indent);
  if (v->error && recurse > 2) return fsh_insp_copy(v->cut);
  // On the heap, sized to the text, a class's name or an Error's header, which may be long.
  char *text = v->error ? fsh_insp_indented(v->text, c->indent) : fsh_insp_copy(v->text);
  int64_t room = strlen(text) + 40;
  char *open = fsh_rt_alloc(room), *cut = fsh_rt_alloc(room);
  if (v->kind == FSH_INSP_ARRAY && v->length) {
    // A typed array, under its name.
    snprintf(open, room, "%s(%lld) [", text, (long long)size);
    snprintf(cut, room, "[%s]", text);
  } else if (v->kind == FSH_INSP_ARRAY) {
    strcpy(open, "[");
    strcpy(cut, "[Array]");
  } else if (v->kind == FSH_INSP_OBJECT) {
    snprintf(open, room, "%s%s{", text, v->length ? " " : "");
    snprintf(cut, room, "[%s]", v->length ? text : "Object");
  } else {
    const char *kind = v->kind == FSH_INSP_MAP ? "Map" : "Set";
    if (v->length) {
      snprintf(open, room, "%s(%lld) [%s] {", text, (long long)size, kind);
      snprintf(cut, room, "[%s [%s]]", text, kind);
    } else {
      snprintf(open, room, "%s(%lld) {", kind, (long long)size);
      snprintf(cut, room, "[%s]", kind);
    }
  }
  fsh_rt_free(text);
  int hidden = c->hidden && v->kind == FSH_INSP_ARRAY;
  if ((size == 0 && fields == 0 && !hidden) || recurse > 2) {
    fsh_sb b = {0};
    if (recurse > 2 && !(size == 0 && fields == 0 && !hidden)) fsh_sb_str(&b, cut);
    else {
      fsh_sb_str(&b, open);
      fsh_sb_str(&b, close);
    }
    fsh_rt_free(open);
    fsh_rt_free(cut);
    return fsh_sb_done(&b);
  }
  recurse++;
  c->depth = recurse;
  int64_t kept = v->kind == FSH_INSP_MAP ? (v->count - fields) / 2 : v->count - fields;
  int64_t rest = size - kept;
  char **output = fsh_rt_alloc((kept + fields + 2) * sizeof(char *));
  int64_t n = 0;
  int numeric = 1;
  c->indent += 2;
  for (int64_t i = 0; i < kept; i++) {
    if (v->kind == FSH_INSP_MAP) {
      fsh_sb b = {0};
      char *k = fsh_insp_value(c, v->items[2 * i], recurse);
      char *x = fsh_insp_value(c, v->items[2 * i + 1], recurse);
      fsh_sb_str(&b, k);
      fsh_sb_str(&b, " => ");
      fsh_sb_str(&b, x);
      fsh_rt_free(k);
      fsh_rt_free(x);
      output[n++] = fsh_sb_done(&b);
      continue;
    }
    char *x = fsh_insp_value(c, v->items[i], recurse);
    if (!v->items[i]->numeric) numeric = 0;
    if (v->kind != FSH_INSP_OBJECT) {
      output[n++] = x;
      continue;
    }
    fsh_sb b = {0};
    const char *key = v->keys[i];
    // An Error's '[cause]' and '[errors]' are written unquoted, as keys shown in brackets are.
    int64_t length = v->lengths[i];
    // An own key named __proto__ is bracketed, so it reads apart from the prototype.
    if (length == 9 && strcmp(key, "__proto__") == 0) fsh_sb_str(&b, "['__proto__']");
    else if ((fsh_insp_identifier(key) && (int64_t)strlen(key) == length) || ((v->error || v->shown) && key[0] == '[')) fsh_sb_str(&b, key);
    else fsh_insp_quote(&b, key, length);
    fsh_sb_str(&b, ": ");
    fsh_sb_str(&b, x);
    fsh_rt_free(x);
    output[n++] = fsh_sb_done(&b);
  }
  c->indent -= 2;
  if (rest > 0) {
    char text[64];
    snprintf(text, sizeof text, "... %lld more item%s", (long long)rest, rest > 1 ? "s" : "");
    output[n++] = fsh_insp_copy(text);
  }
  c->indent += 2;
  for (int64_t i = v->count - fields; i < v->count; i++) {
    fsh_sb b = {0};
    if (fsh_insp_identifier(v->keys[i]) && (int64_t)strlen(v->keys[i]) == v->lengths[i]) fsh_sb_str(&b, v->keys[i]);
    else fsh_insp_quote(&b, v->keys[i], v->lengths[i]);
    fsh_sb_str(&b, ": ");
    char *x = fsh_insp_value(c, v->items[i], recurse);
    fsh_sb_str(&b, x);
    fsh_rt_free(x);
    output[n++] = fsh_sb_done(&b);
  }
  c->indent -= 2;
  // A hidden key comes after the elements; as the array is read at each entry's index, the
  // columns pad as text unless there are elements past the entries shown. Only an
  // entry past the 100th is kept out of them.
  if (hidden) {
    char text[64];
    snprintf(text, sizeof text, "[length]: %lld", (long long)size);
    output[n++] = fsh_insp_copy(text);
    if (size < n) numeric = 0;
  }
  char *result = fsh_insp_reduce(c, output, n, open, close, v->kind == FSH_INSP_ARRAY, n > 100, numeric, recurse);
  for (int64_t i = 0; i < n; i++) fsh_rt_free(output[i]);
  fsh_rt_free(output);
  fsh_rt_free(open);
  fsh_rt_free(cut);
  return result;
}

// The value as console.log prints it, the tree freed: a string on its own as it is, anything
// else laid out.
fsh_str *fsh_rt_insp_done(fsh_insp *v) {
  fsh_str *s;
  if (v->kind == FSH_INSP_STRING) s = fsh_str_of(v->text, v->length);
  else {
    fsh_ictx c = {0, 0, 0};
    char *text = fsh_insp_value(&c, v, 0);
    s = fsh_str_of(text, strlen(text));
    fsh_rt_free(text);
  }
  fsh_insp_free(v);
  return s;
}

// A tree laid out at an inspect depth. The default depth 2 starts at 0, so depth d starts
// at 2 - d, which the trees codegen builds are also cut by.
static char *fsh_insp_at(fsh_insp *v, int64_t depth, int hidden) {
  fsh_ictx c = {0, 0, hidden};
  return fsh_insp_value(&c, v, 2 - depth);
}

// Text being built for JavaScript's String(x) of a value with parts, which codegen writes in.
fsh_sb *fsh_rt_text_new(void) {
  fsh_sb *b = fsh_rt_alloc(sizeof(fsh_sb));
  memset(b, 0, sizeof *b);
  return b;
}

void fsh_rt_text_add(fsh_sb *b, fsh_str *s) {
  FSH_OPEN(s);
  fsh_sb_put(b, s->bytes, s->length);
}

void fsh_rt_text_raw(fsh_sb *b, const char *s) { fsh_sb_str(b, s); }

void fsh_rt_text_i128(fsh_sb *b, __int128 x) {
  char t[41];
  fsh_i128_digits(x, t);
  fsh_sb_str(b, t);
}

void fsh_rt_text_u128(fsh_sb *b, unsigned __int128 x) {
  char t[41];
  fsh_digits128(x, 0, t);
  fsh_sb_str(b, t);
}

void fsh_rt_text_i64(fsh_sb *b, int64_t x) {
  char t[32];
  snprintf(t, sizeof t, "%lld", (long long)x);
  fsh_sb_str(b, t);
}

void fsh_rt_text_u64(fsh_sb *b, int64_t x) {
  char t[32];
  snprintf(t, sizeof t, "%llu", (unsigned long long)x);
  fsh_sb_str(b, t);
}

void fsh_rt_text_f64(fsh_sb *b, double x) {
  char t[32];
  fsh_sb_str(b, fsh_format(x, 0, t));
}

void fsh_rt_text_f32(fsh_sb *b, float x) {
  char t[32];
  fsh_sb_str(b, fsh_format(x, 1, t));
}

fsh_str *fsh_rt_text_done(fsh_sb *b) {
  fsh_str *s = fsh_str_of(b->p ? b->p : "", b->n);
  fsh_rt_free(b->p);
  fsh_rt_free(b);
  return s;
}

// util.format's arguments as codegen describes them: a scalar's value, a string, or for a value
// with parts its String(x), as JavaScript writes it, and its inspect tree, each built only when a
// specifier may ask for it. A float's whole is 1 when it is an f32, written as one. A string is
// lent; the text and tree of a value with parts are the routine's to free.
// An integer too wide for 'whole', a 128-bit one or a bigint, is its exact digits in 'text'.
enum { FSH_FARG_STRING, FSH_FARG_INT, FSH_FARG_UINT, FSH_FARG_FLOAT, FSH_FARG_BOOL, FSH_FARG_NULL, FSH_FARG_PARTS, FSH_FARG_DIGITS, FSH_FARG_BIGINT };

typedef struct {
  int32_t kind;
  int64_t whole;
  double number;
  fsh_str *text;
  fsh_insp *tree;
} fsh_farg;

static void fsh_farg_number(fsh_sb *b, double x) {
  char t[32];
  fsh_sb_str(b, fsh_rt_format_f64(x, t));
}

// A scalar as console.log prints it on its own.
static void fsh_farg_plain(fsh_sb *b, fsh_farg *a) {
  char t[32];
  fsh_str *text = a->text;
  FSH_OPEN(text);
  switch (a->kind) {
    case FSH_FARG_STRING: fsh_sb_put(b, text->bytes, text->length); break;
    case FSH_FARG_INT: snprintf(t, sizeof t, "%lld", (long long)a->whole); fsh_sb_str(b, t); break;
    case FSH_FARG_UINT: snprintf(t, sizeof t, "%llu", (unsigned long long)a->whole); fsh_sb_str(b, t); break;
    case FSH_FARG_FLOAT:
      if (a->whole) fsh_sb_str(b, fsh_rt_format_f32((float)a->number, t));
      else fsh_farg_number(b, a->number);
      break;
    case FSH_FARG_BOOL: fsh_sb_str(b, a->whole ? "true" : "false"); break;
    case FSH_FARG_DIGITS: fsh_sb_put(b, text->bytes, text->length); break;
    case FSH_FARG_BIGINT: fsh_sb_put(b, text->bytes, text->length); fsh_sb_str(b, "n"); break;
    default: fsh_sb_str(b, "null"); break;
  }
}

// An argument inspected at a depth: a string quoted, a value with parts laid out.
static void fsh_farg_inspect(fsh_sb *b, fsh_farg *a, int64_t depth, int hidden) {
  if (a->kind != FSH_FARG_STRING && a->kind != FSH_FARG_PARTS) {
    fsh_farg_plain(b, a);
    return;
  }
  fsh_insp *quoted = a->kind == FSH_FARG_STRING ? fsh_rt_insp_string(a->text) : NULL;
  char *text = fsh_insp_at(quoted ? quoted : a->tree, depth, hidden);
  fsh_sb_str(b, text);
  fsh_rt_free(text);
  if (quoted) fsh_insp_free(quoted);
}

// An argument as String(x) gives it, for parseInt and parseFloat to read.
static fsh_str *fsh_farg_string(fsh_farg *a) {
  if (a->kind == FSH_FARG_STRING || a->kind == FSH_FARG_PARTS) {
    fsh_rt_str_retain(a->text);
    return a->text;
  }
  fsh_sb b = {0};
  if (a->kind == FSH_FARG_FLOAT) {
    char t[32];
    fsh_sb_str(&b, fsh_format(a->number, (int)a->whole, t));
  } else fsh_farg_plain(&b, a);
  fsh_str *s = fsh_str_of(b.p, b.n);
  fsh_rt_free(b.p);
  return s;
}

// JavaScript's parseInt with no radix, as a double: digits after white space, a sign and '0x',
// NaN when none start the text, -0 for a negative zero.
static double fsh_js_parse_int(fsh_str *s) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t n = s->length, i = fsh_js_skip(p, n);
  int negative = i < n && p[i] == '-';
  if (i < n && (p[i] == '-' || p[i] == '+')) i++;
  int hex = i + 1 < n && p[i] == '0' && (p[i + 1] == 'x' || p[i + 1] == 'X');
  if (hex) i += 2;
  int64_t start = i;
  double v = 0;
  if (hex) {
    for (; i < n && fsh_digit(p[i]) < 16; i++) v = v * 16 + fsh_digit(p[i]);
  } else {
    while (i < n && p[i] >= '0' && p[i] <= '9') i++;
    if (i > start) v = fsh_js_strtod(p + start, i - start);
  }
  if (i == start) return NAN;
  return negative ? -v : v;
}

// What %d, %i and %f write: Number(x), parseInt(String(x)) and parseFloat(String(x)), an
// integer written as Fish writes it.
static void fsh_farg_numeric(fsh_sb *b, fsh_farg *a, char spec) {
  // Node writes a bigint's %d and %i with its 'n', and %f as the number it reads.
  if (a->kind == FSH_FARG_INT || a->kind == FSH_FARG_UINT || a->kind == FSH_FARG_DIGITS || (a->kind == FSH_FARG_BIGINT && spec != 'f')) {
    fsh_farg_plain(b, a);
    return;
  }
  if (spec == 'd' && a->kind == FSH_FARG_FLOAT) {
    fsh_farg_plain(b, a);
    return;
  }
  double x = NAN;
  if (spec == 'd' && a->kind != FSH_FARG_STRING && a->kind != FSH_FARG_PARTS) {
    x = a->kind == FSH_FARG_BOOL ? (double)a->whole : 0;
  } else {
    fsh_str *text = a->kind == FSH_FARG_BIGINT ? (fsh_rt_str_retain(a->text), a->text) : fsh_farg_string(a);
    double read;
    if (spec == 'd') x = fsh_rt_parse_number(text, &read) ? read : NAN;
    else if (spec == 'f') x = fsh_rt_parse_float(text, &read) ? read : NAN;
    else x = fsh_js_parse_int(text);
    fsh_rt_str_release(text);
  }
  fsh_farg_number(b, x);
}

// The texts and trees described arguments hold.
static void fsh_fargs_free(fsh_farg *args, int64_t n) {
  for (int64_t i = 0; i < n; i++) {
    if (args[i].kind != FSH_FARG_PARTS && args[i].kind != FSH_FARG_DIGITS && args[i].kind != FSH_FARG_BIGINT) continue;
    if (args[i].text) fsh_rt_str_release(args[i].text);
    if (args[i].tree) fsh_insp_free(args[i].tree);
  }
}

// util.inspect: what %O writes.
fsh_str *fsh_rt_inspect(fsh_farg *a) {
  fsh_sb b = {0};
  fsh_farg_inspect(&b, a, 2, 0);
  fsh_fargs_free(a, 1);
  fsh_str *s = fsh_str_of(b.p ? b.p : "", b.n);
  fsh_rt_free(b.p);
  return s;
}

// A port of Node's formatWithOptionsInternal: with a string first and more after it, each
// specifier takes the next argument while one is left, %% is a percent sign, and any other letter stays as written; the
// arguments left are appended after spaces, strings as they are and anything else inspected.
// %j, JSON, isn't written yet, so it panics where the format was called rather than leave the
// arguments after it out of line.
fsh_str *fsh_rt_format(fsh_farg *args, int64_t n, const char *where) {
  fsh_sb b = {0};
  int64_t a = 0;
  const char *join = "";
  fsh_str *format = n > 1 && args[0].kind == FSH_FARG_STRING ? args[0].text : NULL;
  FSH_OPEN(format);
  if (format) {
    const char *f = format->bytes;
    int64_t length = format->length, last = 0;
    for (int64_t i = 0; i < length - 1; i++) {
      if (f[i] != '%') continue;
      char next = f[++i];
      if (next == '%') {
        fsh_sb_put(&b, f + last, i - last);
        last = i + 1;
        continue;
      }
      if (a + 1 == n || next == 0 || !strchr("sdifoOcj", next)) continue;
      if (next == 'j') {
        fsh_rt_free(b.p);
        fsh_fargs_free(args, n);
        fsh_panic_at(where);
        fsh_rt_panic("'%j' in a format isn't supported yet; pass 'JSON.stringify(x)' to '%s' instead\n");
      }
      fsh_farg *x = &args[++a];
      if (last != i - 1) fsh_sb_put(&b, f + last, i - 1 - last);
      if (next == 's') {
        if (x->kind == FSH_FARG_PARTS) fsh_farg_inspect(&b, x, 0, 0);
        else fsh_farg_plain(&b, x);
      } else if (next == 'o') fsh_farg_inspect(&b, x, 4, 1);
      else if (next == 'O') fsh_farg_inspect(&b, x, 2, 0);
      else if (next != 'c') fsh_farg_numeric(&b, x, next);
      last = i + 1;
    }
    if (last != 0) {
      a++;
      join = " ";
      if (last < length) fsh_sb_put(&b, f + last, length - last);
    }
  }
  for (; a < n; a++) {
    fsh_sb_str(&b, join);
    join = " ";
    if (args[a].kind == FSH_FARG_STRING) fsh_farg_plain(&b, &args[a]);
    else fsh_farg_inspect(&b, &args[a], 2, 0);
  }
  fsh_fargs_free(args, n);
  fsh_str *s = fsh_str_of(b.p ? b.p : "", b.n);
  fsh_rt_free(b.p);
  return s;
}
` + CASEMAP + String.raw`
// A code point found in a sorted table of pairs, by its first column.
static const uint32_t *fsh_lookup(const uint32_t (*table)[2], int64_t n, uint32_t cp) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    if (table[mid][0] == cp) return table[mid];
    if (table[mid][0] < cp) lo = mid + 1;
    else hi = mid - 1;
  }
  return NULL;
}

static int fsh_in(const uint32_t (*ranges)[2], int64_t n, uint32_t cp) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    if (cp < ranges[mid][0]) hi = mid - 1;
    else if (cp > ranges[mid][1]) lo = mid + 1;
    else return 1;
  }
  return 0;
}

#define FSH_COUNT(t) ((int64_t)(sizeof(t) / sizeof(t[0])))

// The code points of WTF-8 text, a lone surrogate as itself, in a buffer the caller frees.
static uint32_t *fsh_code_points(fsh_str *s, int64_t *n) {
  FSH_OPEN(s);
  uint32_t *cps = fsh_rt_alloc((s->length + 1) * sizeof(uint32_t));
  const unsigned char *p = (const unsigned char *)s->bytes;
  *n = 0;
  for (int64_t at = 0; at < s->length;) {
    uint32_t c = p[at];
    if (c < 0x80) at += 1;
    else if (c < 0xE0) c = (c & 0x1F) << 6 | (p[at + 1] & 0x3F), at += 2;
    else if (c < 0xF0) c = fsh_three(p + at), at += 3;
    else c = (c & 0x07) << 18 | (p[at + 1] & 0x3F) << 12 | (p[at + 2] & 0x3F) << 6 | (p[at + 3] & 0x3F), at += 4;
    cps[(*n)++] = c;
  }
  return cps;
}

static char *fsh_put_cp(char *out, uint32_t c) {
  if (c < 0x10000) return out + fsh_put(out, c);
  *out++ = 0xF0 | c >> 18;
  *out++ = 0x80 | (c >> 12 & 0x3F);
  *out++ = 0x80 | (c >> 6 & 0x3F);
  *out++ = 0x80 | (c & 0x3F);
  return out;
}

// Whether a capital sigma at i ends a word, so it lowers to a final sigma: a cased letter
// comes before it and none after, skipping case-ignorable ones, as JavaScript's rule says.
static int fsh_final_sigma(const uint32_t *cps, int64_t n, int64_t i) {
  int64_t j = i - 1;
  while (j >= 0 && fsh_in(fsh_case_ignorable, FSH_COUNT(fsh_case_ignorable), cps[j])) j--;
  if (j < 0 || !fsh_in(fsh_cased, FSH_COUNT(fsh_cased), cps[j])) return 0;
  j = i + 1;
  while (j < n && fsh_in(fsh_case_ignorable, FSH_COUNT(fsh_case_ignorable), cps[j])) j++;
  return j >= n || !fsh_in(fsh_cased, FSH_COUNT(fsh_cased), cps[j]);
}

// JavaScript's toUpperCase (upper) or toLowerCase, code point by code point. ASCII text is
// mapped in one byte loop, or given back when no byte changes. Otherwise a code point may become
// up to three, each at most three times its bytes, so the work is done in three times the length
// and the result copied out at its own size.
fsh_str *fsh_rt_str_case(fsh_str *s, int32_t upper) {
  fsh_str *given = s;
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  unsigned char from = upper ? 'a' : 'A';
  int changes = 0;
  int64_t ascii = 0;
  for (; ascii < s->length && p[ascii] < 0x80; ascii++) changes |= (unsigned char)(p[ascii] - from) < 26;
  if (ascii == s->length) {
    if (!changes) {
      fsh_rt_str_retain(given);
      return given;
    }
    fsh_str *out = fsh_str_new(s->length);
    for (int64_t i = 0; i < s->length; i++) out->own[i] = (unsigned char)(p[i] - from) < 26 ? p[i] ^ 0x20 : p[i];
    return fsh_str_done(out);
  }
  int64_t n;
  uint32_t *cps = fsh_code_points(s, &n);
  fsh_str *out = fsh_str_new(s->length * 3);
  char *at = out->own;
  const uint32_t (*simple)[2] = upper ? fsh_upper : fsh_lower;
  const uint32_t (*special)[4] = upper ? fsh_upper_special : fsh_lower_special;
  int64_t simples = upper ? FSH_COUNT(fsh_upper) : FSH_COUNT(fsh_lower);
  int64_t specials = upper ? FSH_COUNT(fsh_upper_special) : FSH_COUNT(fsh_lower_special);
  for (int64_t i = 0; i < n; i++) {
    uint32_t c = cps[i];
    if (c < 0x80) {
      *at++ = c - from < 26 ? c ^ 0x20 : c;
      continue;
    }
    if (!upper && c == 0x3A3) {
      at = fsh_put_cp(at, fsh_final_sigma(cps, n, i) ? 0x3C2 : 0x3C3);
      continue;
    }
    const uint32_t *found = fsh_lookup(simple, simples, c);
    if (found) {
      at = fsh_put_cp(at, found[1]);
      continue;
    }
    int64_t lo = 0, hi = specials - 1, k = -1;
    while (lo <= hi && k < 0) {
      int64_t mid = (lo + hi) / 2;
      if (special[mid][0] == c) k = mid;
      else if (special[mid][0] < c) lo = mid + 1;
      else hi = mid - 1;
    }
    if (k < 0) {
      at = fsh_put_cp(at, c);
      continue;
    }
    for (int x = 1; x < 4 && special[k][x]; x++) at = fsh_put_cp(at, special[k][x]);
  }
  fsh_str *exact = fsh_str_of(out->own, at - out->own);
  fsh_rt_free(out);
  fsh_rt_free(cps);
  return exact;
}

// The async runtime: tasks polled by one worker thread per core.
//
// A task is a block holding a future's frame, the functions that poll it, drop it and drop
// what it gave, then the poll result it finished with. Its state says whether it is waiting
// (idle), queued, being polled, being polled after a wake, or done. It is freed when the last
// of its references goes: the runtime's while it is alive, each JoinHandle, each timer.
enum { FSH_IDLE, FSH_QUEUED, FSH_RUNNING, FSH_NOTIFIED, FSH_DONE };

typedef struct fsh_task fsh_task;
typedef int32_t (*fsh_poll_fn)(fsh_task *task, void *frame);
typedef void (*fsh_drop_fn)(void *frame);
struct fsh_task {
  int32_t state;
  int32_t outcome;
  // Polled on the blocking pool rather than by a worker: a spawnBlocking call's task.
  int32_t blocking;
  // Set by its JoinHandle's abort(): its next poll drops its frame instead, and it ends with 4.
  int32_t aborted;
  int64_t refs;
  fsh_poll_fn poll;
  fsh_drop_fn drop;
  fsh_drop_fn drop_output;
  fsh_task *joiner;
  fsh_task *prev, *next;
  // The reason it panicked, when its outcome is 3.
  struct fsh_str *panic;
  int64_t frame_size;
  int64_t output_size;
  // In a debug build, the call that spawned it, which its backtraces end with: for a task std
  // spawned with none of the program's frames below, the call that spawned the task doing so.
  const char *spawned;
  // Task inspector metadata: immutable fields set before linking onto fsh_alive; polls and
  // awaiting* updated atomically on the worker polling this task.
  int64_t id;
  const char *name;
  const char *spawn_site;
  int64_t created_ns;
  int64_t polls;
  uint32_t wait_seq;
  const char *awaiting;
  const char *await_site;
  int64_t await_target;
  // The task group it was spawned into, which it holds a count on, and the glue that moves the
  // error it threw out of its output into the group, as the type the group's await throws.
  struct fsh_group *group;
  void (*fail)(void *output, void *error);
  // Its trace context: the two halves of a trace id, the current span's id and the trace's
  // flags, all zero outside any span. A task starts with a copy of its spawner's.
  int64_t trace[4];
  // The request std:log names its entries with, as std's table keys it, 0 outside any; inherited
  // as the trace context is.
  int64_t log;
  // The request budget it counts against, which it holds a count on, inherited at spawn.
  fsh_budget *budget;
  char memory[];
};

static int64_t fsh_now(void);
static int64_t fsh_next_task_id = 0;

static void *fsh_output(fsh_task *t) { return t->memory + t->frame_size; }

// Records what a task is about to park on, with the active user await site when frames are on.
// Uses an even/odd seqlock so concurrent snapshots never read a torn tuple across polls.
static void fsh_task_wait(fsh_task *t, const char *what, int64_t target) {
  if (!t) return;
  uint32_t seq = __atomic_load_n(&t->wait_seq, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 1, __ATOMIC_RELAXED);
  __atomic_thread_fence(__ATOMIC_RELEASE);
  const char *site = fsh_rt_frames ? fsh_rt_frames->site : NULL;
  __atomic_store_n(&t->await_site, site, __ATOMIC_RELAXED);
  __atomic_store_n(&t->await_target, target, __ATOMIC_RELAXED);
  __atomic_store_n(&t->awaiting, what, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 2, __ATOMIC_RELEASE);
}

// A worker's queue: a ring of tasks, guarded by its own lock, which other workers steal from.
// The lock is a spin lock, held for a few loads and stores: a mutex that a thief contends for
// sleeps in the kernel, which costs more than the work it guards.
typedef struct {
  int32_t lock;
  fsh_task **ring;
  int64_t head, count, capacity;
} fsh_queue;

static int64_t fsh_workers = 0;
static fsh_queue *fsh_queues = NULL;
static fsh_queue fsh_injected = { 0, NULL, 0, 0, 0 };
static pthread_t *fsh_threads = NULL;
static _Thread_local int64_t fsh_worker = -1;
// Workers with nothing to do wait here until a task is queued or the runtime stops.
static pthread_mutex_t fsh_park = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_parked = PTHREAD_COND_INITIALIZER;
static int64_t fsh_queued = 0;
// Workers waiting on fsh_parked, and workers awake with nothing to run that are looking for a
// task. Queuing one wakes a parked worker only when none is looking, so on a busy runtime a wake
// costs no lock and no system call, as Go's and tokio's schedulers do.
static int64_t fsh_idle = 0;
static int64_t fsh_searching = 0;
static int64_t fsh_stopped = 0;
static pthread_cond_t fsh_left = PTHREAD_COND_INITIALIZER;
// The tasks not yet done, dropped when the runtime stops, in lists picked by task id so tasks
// starting and ending on different workers don't contend for one lock; a task's list's lock also
// guards its joiner. How the program ends is announced under fsh_alive_lock.
#define FSH_ALIVE_SHARDS 16
typedef struct { pthread_mutex_t lock; fsh_task *head; } __attribute__((aligned(64))) fsh_alive_shard;
static fsh_alive_shard fsh_alive[FSH_ALIVE_SHARDS] = { [0 ... FSH_ALIVE_SHARDS - 1] = { PTHREAD_MUTEX_INITIALIZER, NULL } };
static pthread_mutex_t fsh_alive_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_finished = PTHREAD_COND_INITIALIZER;
static int32_t fsh_panicked = 0;
static fsh_task *fsh_main_task = NULL;
// The task this thread is polling, whose trace context is the current one; code that runs
// outside any task, as a program with no async main does, has the thread's own.
static _Thread_local fsh_task *fsh_current = NULL;
static _Thread_local int64_t fsh_trace_root[4];
static _Thread_local int64_t fsh_log_root;
// Set by the claim that starts the timer task, for the task its thread makes next: the timer
// task has no context, so a timer's callback starts a trace of its own, whichever span was
// current when the first timer was set.
static _Thread_local int32_t fsh_timeouts_starting = 0;
// The task running timers' callbacks, once one is set.
static fsh_task *fsh_timeouts_task = NULL;
// Blocking tasks not yet done, which the runtime's end can't drop while a pool thread may poll one.
static int64_t fsh_blocking_live = 0;
// Blocking tasks done whose pool thread is still letting go of them. The runtime's end waits for
// these, or the blocks that thread is about to free would be counted as leaks.
static int64_t fsh_blocking_ending = 0;

static void fsh_relax(void);

static void fsh_queue_lock(fsh_queue *q) {
  for (int spins = 0; __atomic_exchange_n(&q->lock, 1, __ATOMIC_ACQUIRE); spins++) {
    // Its holder may have been preempted, so a long wait gives up the processor.
    while (__atomic_load_n(&q->lock, __ATOMIC_RELAXED)) {
      if (++spins > 100) sched_yield();
      else fsh_relax();
    }
  }
}

static void fsh_queue_unlock(fsh_queue *q) {
  __atomic_store_n(&q->lock, 0, __ATOMIC_RELEASE);
}

static int fsh_push_checked(fsh_queue *q, fsh_task *t, int check_stopping) {
  fsh_queue_lock(q);
  if (check_stopping && __atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) {
    fsh_queue_unlock(q);
    return 0;
  }
  if (q->count == q->capacity) {
    int64_t capacity = q->capacity ? q->capacity * 2 : 64;
    fsh_task **ring = malloc(capacity * sizeof(fsh_task *));
    for (int64_t i = 0; i < q->count; i++) ring[i] = q->ring[(q->head + i) % q->capacity];
    free(q->ring);
    q->ring = ring;
    q->head = 0;
    q->capacity = capacity;
  }
  q->ring[(q->head + q->count) % q->capacity] = t;
  __atomic_store_n(&q->count, q->count + 1, __ATOMIC_RELAXED);
  fsh_queue_unlock(q);
  return 1;
}

static void fsh_push(fsh_queue *q, fsh_task *t) {
  (void)fsh_push_checked(q, t, 0);
}

// A queue holding fewer than least tasks is passed over without its lock.
static fsh_task *fsh_pop(fsh_queue *q, int64_t least) {
  if (__atomic_load_n(&q->count, __ATOMIC_RELAXED) < least) return NULL;
  fsh_queue_lock(q);
  fsh_task *t = NULL;
  if (q->count >= least) {
    t = q->ring[q->head];
    q->head = (q->head + 1) % q->capacity;
    __atomic_store_n(&q->count, q->count - 1, __ATOMIC_RELAXED);
  }
  fsh_queue_unlock(q);
  return t;
}

static void fsh_pool_task(fsh_task *t);

// Wakes a parked worker unless one is already looking for a task. The counts are sequentially
// consistent against a parking worker's, which counts itself idle before it reads fsh_queued:
// either this sees it idle, or it sees the task queued and doesn't wait.
static void fsh_notify(void) {
  if (__atomic_load_n(&fsh_searching, __ATOMIC_SEQ_CST) > 0 || __atomic_load_n(&fsh_idle, __ATOMIC_SEQ_CST) == 0) return;
  // Taking the lock waits out a worker between counting itself idle and waiting; the signal is
  // sent after, so the worker it wakes doesn't then wait for the lock.
  pthread_mutex_lock(&fsh_park);
  pthread_mutex_unlock(&fsh_park);
  pthread_cond_signal(&fsh_parked);
}

static fsh_task **fsh_sim_ready = NULL;
static int64_t fsh_sim_ready_count = 0, fsh_sim_ready_cap = 0;

static void fsh_sim_ready_push(fsh_task *t) {
  if (fsh_sim_ready_count == fsh_sim_ready_cap) {
    int64_t cap = fsh_sim_ready_cap ? fsh_sim_ready_cap * 2 : 64;
    fsh_sim_ready = realloc(fsh_sim_ready, (size_t)cap * sizeof(fsh_task *));
    fsh_sim_ready_cap = cap;
  }
  fsh_sim_ready[fsh_sim_ready_count++] = t;
}

// Queues a task: on the waking worker's own queue, or from any other thread on the shared
// one, then lets a parked worker know. A blocking task goes to the blocking pool instead.
static void fsh_schedule(fsh_task *t) {
  if (fsh_sim_active) {
    fsh_sim_ready_push(t);
    return;
  }
  if (t->blocking) return fsh_pool_task(t);
  if (fsh_worker >= 0) fsh_push(&fsh_queues[fsh_worker], t);
  else if (!fsh_push_checked(&fsh_injected, t, 1)) return;
  __atomic_fetch_add(&fsh_queued, 1, __ATOMIC_SEQ_CST);
  fsh_notify();
}

void fsh_rt_signal_abort(struct fsh_signal *s);
void fsh_rt_signal_release(struct fsh_signal *s);

static void fsh_budget_release(fsh_budget *b) {
  if (!b || __atomic_sub_fetch(&b->refs, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_rt_signal_release(b->signal);
  fsh_rt_free(b);
}

static void fsh_budget_spawned(fsh_budget *b) {
  __atomic_add_fetch(&b->refs, 1, __ATOMIC_RELAXED);
  if (__atomic_add_fetch(&b->tasks, 1, __ATOMIC_RELAXED) > b->max_tasks && b->max_tasks > 0) fsh_budget_over(b, 2);
}

// A poll of a task holding the budget ended, having taken ns: charged as CPU, since a poll doesn't
// block, and the place a limit gone over is acted on, the signal aborted once.
static void fsh_budget_polled(fsh_budget *b, int64_t ns) {
  if (__atomic_add_fetch(&b->cpu_ns, ns, __ATOMIC_RELAXED) > b->max_cpu_ns && b->max_cpu_ns > 0) fsh_budget_over(b, 3);
  int32_t none = 0;
  if (__atomic_load_n(&b->over, __ATOMIC_ACQUIRE) && __atomic_compare_exchange_n(&b->aborted, &none, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) fsh_rt_signal_abort(b->signal);
}

struct fsh_group;
static void fsh_group_done(struct fsh_group *g, fsh_task *t, int32_t result);
void fsh_rt_group_release(struct fsh_group *g);

void fsh_task_release(fsh_task *t) {
  if (__atomic_sub_fetch(&t->refs, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (t->outcome == 1 || t->outcome == 2) t->drop_output(fsh_output(t));
  fsh_rt_str_release(t->panic);
  fsh_rt_group_release(t->group);
  fsh_budget_release(t->budget);
  fsh_rt_free(t);
}

// A waker: runs the task again soon. Waking one being polled has it polled again after.
void fsh_rt_wake(fsh_task *t) {
  for (;;) {
    int32_t state = __atomic_load_n(&t->state, __ATOMIC_ACQUIRE);
    if (state == FSH_IDLE) {
      if (__atomic_compare_exchange_n(&t->state, &state, FSH_QUEUED, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return fsh_schedule(t);
    } else if (state == FSH_RUNNING) {
      if (__atomic_compare_exchange_n(&t->state, &state, FSH_NOTIFIED, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return;
    } else return;
  }
}

static fsh_alive_shard *fsh_shard_of(fsh_task *t) {
  return &fsh_alive[(uint64_t)t->id % FSH_ALIVE_SHARDS];
}

// Takes a task off its list, under that list's lock.
static void fsh_unlink(fsh_task *t) {
  if (t->prev) t->prev->next = t->next;
  else fsh_shard_of(t)->head = t->next;
  if (t->next) t->next->prev = t->prev;
  t->prev = t->next = NULL;
}

// Polls a task once. Pending, it waits for a wake, or goes round again if one came while it
// ran. Finished, its output is kept and whoever awaits it is woken. A panic in main, or in the
// timer task, ends the program; in a spawned task, it ends only that task, its frame dropped
// where it stopped and its reason kept for whoever awaits it, as tokio's tasks do.
static void fsh_run(fsh_task *t) {
  __atomic_store_n(&t->state, FSH_RUNNING, __ATOMIC_RELEASE);
  __atomic_fetch_add(&t->polls, 1, __ATOMIC_RELAXED);
  uint32_t seq = __atomic_load_n(&t->wait_seq, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 1, __ATOMIC_RELAXED);
  __atomic_thread_fence(__ATOMIC_RELEASE);
  __atomic_store_n(&t->await_site, NULL, __ATOMIC_RELAXED);
  __atomic_store_n(&t->await_target, 0, __ATOMIC_RELAXED);
  __atomic_store_n(&t->awaiting, NULL, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 2, __ATOMIC_RELEASE);
  // A task's stack starts at its own root, whoever polls it, and a panic it unwound with leaves
  // its frames behind for this reset to drop.
  fsh_frame *frames = fsh_rt_frames;
  const char *spawned = fsh_spawned_at;
  fsh_task *current = fsh_current;
  fsh_rt_frames = NULL;
  fsh_spawned_at = t->spawned;
  fsh_current = t;
  fsh_budget *budget = fsh_budget_now;
  fsh_budget_now = t->budget;
  // A blocking-pool poll may wait on I/O, so only a worker's polls are timed.
  int32_t timed = t->budget && !t->blocking;
  int64_t began = timed ? fsh_now() : 0;
  int32_t result = __atomic_load_n(&t->aborted, __ATOMIC_ACQUIRE) ? 4 : t->poll(t, t->memory);
  fsh_budget_now = budget;
  fsh_rt_frames = frames;
  fsh_spawned_at = spawned;
  fsh_current = current;
  if (t->budget) fsh_budget_polled(t->budget, timed ? fsh_now() - began : 0);
  // The timer task registers itself in its own poll, so this sees it set by now.
  int32_t announced = t == fsh_main_task || t == __atomic_load_n(&fsh_timeouts_task, __ATOMIC_ACQUIRE);
  if (result == 3 && announced) {
    pthread_mutex_lock(&fsh_alive_lock);
    fsh_panic_began = 1;
    fsh_panicked = 1;
    pthread_cond_broadcast(&fsh_finished);
    pthread_mutex_unlock(&fsh_alive_lock);
    return;
  }
  if (result == 3) {
    t->drop(t->memory);
    t->panic = fsh_rt_str_from_cstring(fsh_reason);
  }
  if (result == 4) t->drop(t->memory);
  if (result == 0) {
    int32_t running = FSH_RUNNING;
    if (__atomic_compare_exchange_n(&t->state, &running, FSH_IDLE, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return;
    __atomic_store_n(&t->state, FSH_QUEUED, __ATOMIC_RELEASE);
    return fsh_schedule(t);
  }
  fsh_alive_shard *shard = fsh_shard_of(t);
  pthread_mutex_lock(&shard->lock);
  t->outcome = result;
  __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
  fsh_unlink(t);
  fsh_task *joiner = t->joiner;
  t->joiner = NULL;
  pthread_mutex_unlock(&shard->lock);
  // Announced after it is done, so a wait that saw it not done is already waiting.
  if (announced) {
    pthread_mutex_lock(&fsh_alive_lock);
    pthread_cond_broadcast(&fsh_finished);
    pthread_mutex_unlock(&fsh_alive_lock);
  }
  // Before the joiner wakes, so a main that ends once it is woken sees this one done.
  int32_t blocking = t->blocking;
  if (blocking) {
    __atomic_add_fetch(&fsh_blocking_ending, 1, __ATOMIC_RELEASE);
    __atomic_sub_fetch(&fsh_blocking_live, 1, __ATOMIC_RELEASE);
  }
  if (t->group) fsh_group_done(t->group, t, result);
  if (joiner) {
    fsh_rt_wake(joiner);
    fsh_task_release(joiner);
  }
  fsh_task_release(t);
  if (blocking) __atomic_sub_fetch(&fsh_blocking_ending, 1, __ATOMIC_RELEASE);
}

// The next task for a worker: its own queue's first, else the shared queue's, else one taken
// from another worker's queue holding at least least tasks.
static fsh_task *fsh_next_task(int64_t me, int64_t least) {
  fsh_task *t = fsh_pop(&fsh_queues[me], 1);
  if (!t) t = fsh_pop(&fsh_injected, 1);
  for (int64_t i = 1; !t && i < fsh_workers; i++) t = fsh_pop(&fsh_queues[(me + i) % fsh_workers], least);
  if (t) __atomic_fetch_sub(&fsh_queued, 1, __ATOMIC_SEQ_CST);
  return t;
}

static int64_t fsh_now(void);

static void fsh_relax(void) {
#if defined(__x86_64__)
  __builtin_ia32_pause();
#elif defined(__aarch64__)
  __asm__ volatile("yield");
#endif
}

// A worker that ran out of tasks looks for one a while before it parks, since on a busy
// runtime another is likely queued within microseconds and parking and waking cost system
// calls. A worker's only task is left to it at first: it is likely queued by the task that
// worker is polling, which will soon end its poll and run it there, warm in its cache, as Go
// leaves a running worker's next goroutine.
static fsh_task *fsh_search(int64_t me) {
  int64_t start = fsh_now();
  for (int64_t spins = 0;; spins++) {
    int64_t waited = spins % 64 == 63 ? fsh_now() - start : 0;
    if (waited > 50000 || __atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) return NULL;
    fsh_task *t = fsh_next_task(me, waited > 10000 ? 1 : 2);
    if (t) return t;
    for (int i = 0; i < 8; i++) fsh_relax();
  }
}

static void *fsh_work(void *arg) {
  fsh_stack_guard("worker");
  fsh_worker = (int64_t)arg;
  int32_t searching = 0;
#ifdef FSH_PROFILE
  int prof_slot = fsh_prof_register();
#endif
  // A stopping runtime runs nothing more, however much is queued.
  while (!__atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) {
    fsh_task *t = fsh_next_task(fsh_worker, 2);
    // At most two workers look at once; the rest park.
    if (!t && (searching || __atomic_load_n(&fsh_searching, __ATOMIC_SEQ_CST) < 2)) {
      if (!searching) __atomic_fetch_add(&fsh_searching, 1, __ATOMIC_SEQ_CST);
      searching = 1;
      t = fsh_search(fsh_worker);
    }
    if (searching) {
      searching = 0;
      // The last looker to find a task hands the looking on, for whatever else is queued.
      if (__atomic_sub_fetch(&fsh_searching, 1, __ATOMIC_SEQ_CST) == 0 && t && __atomic_load_n(&fsh_queued, __ATOMIC_SEQ_CST) > 0) fsh_notify();
    }
    if (t) {
      fsh_run(t);
      continue;
    }
    pthread_mutex_lock(&fsh_park);
    __atomic_fetch_add(&fsh_idle, 1, __ATOMIC_SEQ_CST);
    while (__atomic_load_n(&fsh_queued, __ATOMIC_SEQ_CST) <= 0 && !__atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) pthread_cond_wait(&fsh_parked, &fsh_park);
    __atomic_fetch_sub(&fsh_idle, 1, __ATOMIC_SEQ_CST);
    pthread_mutex_unlock(&fsh_park);
    // Woken, it looks for the task it was woken for.
    searching = 1;
    __atomic_fetch_add(&fsh_searching, 1, __ATOMIC_SEQ_CST);
  }
  if (searching) __atomic_fetch_sub(&fsh_searching, 1, __ATOMIC_SEQ_CST);
#ifdef FSH_PROFILE
  fsh_prof_unregister(prof_slot);
#endif
  fsh_thread_leave();
  pthread_mutex_lock(&fsh_park);
  fsh_stopped++;
  pthread_cond_broadcast(&fsh_left);
  pthread_mutex_unlock(&fsh_park);
  return NULL;
}

// A new task for a future's frame, which it takes over: alive, and with one more reference for
// whoever made it. Not yet queued.
static fsh_task *fsh_task_new(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site, int32_t blocking) {
  fsh_task *t = fsh_rt_alloc(sizeof(fsh_task) + frame_size + output_size);
  memcpy(t->memory, frame, frame_size);
  t->frame_size = frame_size;
  t->output_size = output_size;
  t->poll = poll;
  t->drop = drop;
  t->drop_output = drop_output;
  t->outcome = 0;
  t->blocking = blocking;
  t->aborted = 0;
  t->refs = 2;
  t->joiner = NULL;
  t->panic = NULL;
  t->group = NULL;
  t->fail = NULL;
  t->state = FSH_QUEUED;
  t->spawned = fsh_rt_frames ? fsh_rt_frames->site : fsh_spawned_at;
  t->id = __atomic_add_fetch(&fsh_next_task_id, 1, __ATOMIC_RELAXED);
  t->name = name ? name : "";
  t->spawn_site = site ? site : t->spawned;
  t->created_ns = fsh_now();
  t->polls = 0;
  t->wait_seq = 0;
  t->awaiting = NULL;
  t->await_site = NULL;
  t->await_target = 0;
  if (fsh_timeouts_starting) memset(t->trace, 0, sizeof t->trace);
  else memcpy(t->trace, fsh_current ? fsh_current->trace : fsh_trace_root, sizeof t->trace);
  t->log = fsh_timeouts_starting ? 0 : fsh_current ? fsh_current->log : fsh_log_root;
  t->budget = fsh_timeouts_starting ? NULL : fsh_budget_now;
  if (t->budget) fsh_budget_spawned(t->budget);
  fsh_timeouts_starting = 0;
  fsh_alive_shard *shard = fsh_shard_of(t);
  pthread_mutex_lock(&shard->lock);
  t->prev = NULL;
  t->next = shard->head;
  if (shard->head) shard->head->prev = t;
  shard->head = t;
  pthread_mutex_unlock(&shard->lock);
  return t;
}

static void fsh_rt_start_background(void);

// The same, queued. In a library nothing started the runtime, so its first spawn does.
fsh_task *fsh_rt_spawn(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  if (!fsh_queues && !fsh_sim_active) fsh_rt_start_background();
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 0);
  fsh_schedule(t);
  return t;
}

// The same, every poll run on the blocking pool, so it may block or compute for long without
// holding up a worker.
fsh_task *fsh_rt_spawn_blocking(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 1);
  __atomic_add_fetch(&fsh_blocking_live, 1, __ATOMIC_RELAXED);
  fsh_schedule(t);
  return t;
}

// The same, its first poll run here and now, as a JS callback's first part runs where it is
// called; the task is queued only if that poll waits.
fsh_task *fsh_rt_spawn_now(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 0);
  fsh_run(t);
  return t;
}

// The current trace context, read and replaced whole. It is the polled task's, so only the
// thread polling that task touches it.
void fsh_rt_trace_get(int64_t *out) {
  memcpy(out, fsh_current ? fsh_current->trace : fsh_trace_root, sizeof fsh_trace_root);
}

void fsh_rt_trace_set(const int64_t *words) {
  memcpy(fsh_current ? fsh_current->trace : fsh_trace_root, words, sizeof fsh_trace_root);
}

int64_t fsh_rt_log_get(void) {
  return fsh_current ? fsh_current->log : fsh_log_root;
}

void fsh_rt_log_set(int64_t request) {
  if (fsh_current) fsh_current->log = request;
  else fsh_log_root = request;
}

// The environment and the random source under names only std's tracing declares: a std module
// declares the C functions it calls, and one name declared by both would be declared twice.
const char *fsh_rt_trace_env(const char *name) {
  return getenv(name);
}

void fsh_rt_trace_ids(int64_t *out, int64_t count) {
  fsh_rt_random_fill((uint8_t *)out, count * 8);
}

// Awaits a spawned task: when it is done, its poll result is copied to out, which then owns
// it, and its outcome given; until then the awaiting task is woken when it finishes. A task that
// panicked gives 3 and its reason through why, for 'join()'; awaited plainly, with why null, its
// awaiter panics in turn at at, as Rust's 'join().unwrap()' does.
int32_t fsh_rt_join(fsh_task *t, fsh_task *waiter, void *out, const char *at, fsh_str **why) {
  fsh_alive_shard *shard = fsh_shard_of(t);
  pthread_mutex_lock(&shard->lock);
  if (__atomic_load_n(&t->state, __ATOMIC_ACQUIRE) == FSH_DONE) {
    pthread_mutex_unlock(&shard->lock);
    int32_t outcome = t->outcome;
    if (outcome == 3 && why) {
      fsh_rt_str_retain(t->panic);
      *why = t->panic;
      return 3;
    }
    // An aborted task fails its join() as a TaskPanic would, and a plain await panics.
    if (outcome == 4 && why) {
      *why = fsh_rt_str_from_cstring("the task was aborted");
      return 3;
    }
    if (outcome == 4) {
      const char reason[] = "a task this awaited was aborted";
      fsh_panic_at(at);
      fputs(reason, stderr);
      fsh_panic_reason(reason, sizeof reason - 1);
      fsh_rt_panic("\nawait 'handle.join()' to catch it as a TaskPanic instead\n");
    }
    if (outcome == 3) {
      char reason[1100];
      fsh_str *panic = t->panic;
      FSH_OPEN(panic);
      int n = snprintf(reason, sizeof reason, "a task this awaited panicked: %.*s", (int)panic->length, panic->bytes);
      fsh_panic_at(at);
      fputs(reason, stderr);
      fsh_panic_reason(reason, n < (int)sizeof reason ? (size_t)n : sizeof reason - 1);
      fsh_rt_panic("\nawait 'handle.join()' to catch it as a TaskPanic instead\n");
    }
    memcpy(out, fsh_output(t), t->output_size);
    t->outcome = 0;
    return outcome;
  }
  if (t->joiner != waiter) {
    __atomic_fetch_add(&waiter->refs, 1, __ATOMIC_RELAXED);
    t->joiner = waiter;
  }
  int64_t target_id = t->id;
  pthread_mutex_unlock(&shard->lock);
  fsh_task_wait(waiter, "join", target_id);
  return 0;
}

// An index from a pair of words to a pointer, open addressed with linear probing. A first word
// of 0 marks a free slot, and a removal shifts the run after it back rather than leaving a
// tombstone, so a long-lived index never fills with them.
typedef struct { uintptr_t a, b; void *value; } fsh_slot;
typedef struct { fsh_slot *slots; int64_t used, size; } fsh_index;

static uint64_t fsh_slot_hash(uintptr_t a, uintptr_t b) {
  uint64_t h = ((uint64_t)a ^ (uint64_t)b * 0x9E3779B97F4A7C15ull) * 0xBF58476D1CE4E5B9ull;
  return h ^ h >> 31;
}

static fsh_slot *fsh_index_find(fsh_index *ix, uintptr_t a, uintptr_t b) {
  if (ix->used == 0) return NULL;
  uint64_t mask = (uint64_t)ix->size - 1;
  for (uint64_t i = fsh_slot_hash(a, b) & mask;; i = (i + 1) & mask) {
    fsh_slot *s = &ix->slots[i];
    if (!s->a) return NULL;
    if (s->a == a && s->b == b) return s;
  }
}

static void fsh_index_put(fsh_index *ix, uintptr_t a, uintptr_t b, void *value) {
  if ((ix->used + 1) * 2 > ix->size) {
    fsh_index old = *ix;
    ix->size = old.size ? old.size * 2 : 8;
    ix->slots = fsh_rt_alloc(ix->size * (int64_t)sizeof(fsh_slot));
    memset(ix->slots, 0, (size_t)ix->size * sizeof(fsh_slot));
    ix->used = 0;
    for (int64_t i = 0; i < old.size; i++) if (old.slots[i].a) fsh_index_put(ix, old.slots[i].a, old.slots[i].b, old.slots[i].value);
    fsh_rt_free(old.slots);
  }
  uint64_t mask = (uint64_t)ix->size - 1, i = fsh_slot_hash(a, b) & mask;
  while (ix->slots[i].a) i = (i + 1) & mask;
  ix->slots[i] = (fsh_slot){ a, b, value };
  ix->used++;
}

static void fsh_index_remove(fsh_index *ix, fsh_slot *s) {
  uint64_t mask = (uint64_t)ix->size - 1, hole = (uint64_t)(s - ix->slots);
  for (uint64_t j = (hole + 1) & mask; ix->slots[j].a; j = (j + 1) & mask) {
    // An entry moves back into the hole when the hole lies between its home slot and it.
    uint64_t home = fsh_slot_hash(ix->slots[j].a, ix->slots[j].b) & mask;
    if (((j - home) & mask) >= ((j - hole) & mask)) {
      ix->slots[hole] = ix->slots[j];
      hole = j;
    }
  }
  ix->slots[hole].a = 0;
  ix->used--;
}

static void fsh_index_free(fsh_index *ix) {
  fsh_rt_free(ix->slots);
  *ix = (fsh_index){ NULL, 0, 0 };
}

// Timers: a heap of deadlines, earliest first, and a thread that wakes each task when its
// deadline passes. Each entry holds a reference to its task.
// A timer wakes a sleeping task, or with a signal, aborts it for 'AbortSignal.timeout'.
// A sleep's timer is tagged with the sleep's frame, so cancelling one leaves its task's others.
typedef struct { int64_t deadline; uint64_t seq; fsh_task *task; struct fsh_signal *signal; void *tag; } fsh_timer;
void fsh_rt_signal_abort(struct fsh_signal *s);
void fsh_rt_signal_abort_with(struct fsh_signal *s, fsh_str *reason);
void fsh_rt_signal_release(struct fsh_signal *s);
static pthread_mutex_t fsh_timer_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_timer_changed = PTHREAD_COND_INITIALIZER;
static fsh_timer *fsh_timers = NULL;
static int64_t fsh_timer_count = 0, fsh_timer_capacity = 0;
static uint64_t fsh_timer_seq = 0;
static int32_t fsh_timers_stopping = 0;
static pthread_t fsh_timer_thread;

static int64_t fsh_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return fsh_sim_now_ns;
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static int fsh_timer_before(fsh_timer a, fsh_timer b) {
  return a.deadline < b.deadline || (a.deadline == b.deadline && a.seq < b.seq);
}

// The timer task's wake for the next setTimeout, of which one is armed at a time: its tag, its
// seq and its place in the heap, kept as the heap moves it, so taking it out needs no search.
static char fsh_wake_tag;
static uint64_t fsh_wake_seq = 0;
static int64_t fsh_wake_at = -1;

static void fsh_timer_moved(int64_t at) {
  if (fsh_timers[at].tag == &fsh_wake_tag && fsh_timers[at].seq == fsh_wake_seq) fsh_wake_at = at;
}

static void fsh_timer_swap(int64_t a, int64_t b) {
  fsh_timer t = fsh_timers[a];
  fsh_timers[a] = fsh_timers[b];
  fsh_timers[b] = t;
  fsh_timer_moved(a);
  fsh_timer_moved(b);
}

// The timer at a place is leaving the heap, and the last one moves into it.
static void fsh_timer_vacate(int64_t at) {
  if (fsh_timers[at].tag == &fsh_wake_tag && fsh_timers[at].seq == fsh_wake_seq) fsh_wake_at = -1;
  fsh_timers[at] = fsh_timers[--fsh_timer_count];
  if (at < fsh_timer_count) fsh_timer_moved(at);
}

static void fsh_timer_add(int64_t deadline, fsh_task *task, struct fsh_signal *signal, void *tag) {
  pthread_mutex_lock(&fsh_timer_lock);
  if (fsh_timer_count == fsh_timer_capacity) {
    fsh_timer_capacity = fsh_timer_capacity ? fsh_timer_capacity * 2 : 64;
    fsh_timers = realloc(fsh_timers, fsh_timer_capacity * sizeof(fsh_timer));
  }
  int64_t at = fsh_timer_count++;
  fsh_timers[at] = (fsh_timer){ deadline, ++fsh_timer_seq, task, signal, tag };
  if (tag == &fsh_wake_tag) {
    fsh_wake_seq = fsh_timer_seq;
    fsh_wake_at = at;
  }
  while (at > 0 && fsh_timer_before(fsh_timers[at], fsh_timers[(at - 1) / 2])) {
    fsh_timer_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
  // The timer thread waits for the earliest deadline, so only a new earliest one changes its wait.
  if (at == 0 && !fsh_sim_active) pthread_cond_signal(&fsh_timer_changed);
  pthread_mutex_unlock(&fsh_timer_lock);
}

static fsh_timer fsh_timer_take(void) {
  fsh_timer taken = fsh_timers[0];
  fsh_timer_vacate(0);
  for (int64_t at = 0;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_timer_count && fsh_timer_before(fsh_timers[left], fsh_timers[least])) least = left;
    if (right < fsh_timer_count && fsh_timer_before(fsh_timers[right], fsh_timers[least])) least = right;
    if (least == at) break;
    fsh_timer_swap(at, least);
    at = least;
  }
  return taken;
}

// Takes the timer at a place in the heap out of it, under the timers' lock.
static void fsh_timer_remove(int64_t at) {
  fsh_timer_vacate(at);
  if (at == fsh_timer_count) return;
  while (at > 0 && fsh_timer_before(fsh_timers[at], fsh_timers[(at - 1) / 2])) {
    fsh_timer_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
  for (;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_timer_count && fsh_timer_before(fsh_timers[left], fsh_timers[least])) least = left;
    if (right < fsh_timer_count && fsh_timer_before(fsh_timers[right], fsh_timers[least])) least = right;
    if (least == at) break;
    fsh_timer_swap(at, least);
    at = least;
  }
}

// Takes the timer task set with tag off the heap, if it is there, giving up its count on the task;
// a sleep's state, when given, is marked cancelled under the timers' lock. A tag that isn't a
// sleep's frame, as a connect attempt's socket, has no state to mark.
static void fsh_timer_cancel(fsh_task *task, void *tag, int32_t *state) {
  pthread_mutex_lock(&fsh_timer_lock);
  int64_t at = 0;
  while (at < fsh_timer_count && (fsh_timers[at].task != task || fsh_timers[at].tag != tag)) at++;
  if (at == fsh_timer_count) return (void)pthread_mutex_unlock(&fsh_timer_lock);
  fsh_timer_remove(at);
  if (state) *state = 2;
  pthread_mutex_unlock(&fsh_timer_lock);
  fsh_task_release(task);
}

// An aborted or cancelled sleep takes its timer off the heap, so it neither waits out its deadline
// holding the task nor wakes it later; one never polled has none. Its state marks it cancelled, so
// an async generator paused on it, polled again, re-arms its timer for the same deadline.
// ponytail: an O(n) search for the entry, a handle kept in the frame if timer heaps grow large
void fsh_rt_sleep_cancel(fsh_task *task, void *frame) {
  fsh_timer_cancel(task, frame, frame);
}

// Takes the timer task's armed wake off the heap, if it hasn't fired, giving up its count.
static void fsh_timer_unarm(void) {
  pthread_mutex_lock(&fsh_timer_lock);
  int64_t at = fsh_wake_at;
  fsh_task *task = at >= 0 ? fsh_timers[at].task : NULL;
  if (at >= 0) fsh_timer_remove(at);
  pthread_mutex_unlock(&fsh_timer_lock);
  if (task) fsh_task_release(task);
}

// What a timer does when it fires, or is dropped at shutdown: its count on the task or signal
// is given up either way.
static void fsh_timer_fire(fsh_timer t, int32_t fire) {
  if (t.signal) {
    if (fire) {
      // As JavaScript's TimeoutError words it.
      fsh_str *why = fsh_rt_str_from_cstring("The operation was aborted due to timeout");
      fsh_rt_signal_abort_with(t.signal, why);
      fsh_rt_str_release(why);
    }
    fsh_rt_signal_release(t.signal);
    return;
  }
  if (fire) fsh_rt_wake(t.task);
  fsh_task_release(t.task);
}

static void *fsh_timing(void *arg) {
  pthread_mutex_lock(&fsh_timer_lock);
  while (!fsh_timers_stopping) {
    if (fsh_timer_count > 0 && fsh_timers[0].deadline <= fsh_now()) {
      fsh_timer due = fsh_timer_take();
      pthread_mutex_unlock(&fsh_timer_lock);
      fsh_timer_fire(due, 1);
      pthread_mutex_lock(&fsh_timer_lock);
      continue;
    }
    if (fsh_timer_count == 0) {
      pthread_cond_wait(&fsh_timer_changed, &fsh_timer_lock);
      continue;
    }
    // Condition waits take a wall-clock time, so the wait is the monotonic gap from now.
    int64_t gap = fsh_timers[0].deadline - fsh_now();
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    int64_t nanos = until.tv_nsec + gap % 1000000000;
    until.tv_sec += gap / 1000000000 + nanos / 1000000000;
    until.tv_nsec = nanos % 1000000000;
    pthread_cond_timedwait(&fsh_timer_changed, &fsh_timer_lock, &until);
  }
  pthread_mutex_unlock(&fsh_timer_lock);
  return arg;
}

// The callbacks setTimeout and setInterval set, a heap earliest first and ties in the order set
// (seq), which the prelude's one timer task runs in turn, with each timer's place in it by id and
// a count of the strong ones. Each holds its callable's block and vtable.
// weak: a timer that runs while the program does but doesn't keep it running, as an unref'd one.
typedef struct { int64_t deadline, id, every; uint64_t seq; void *block; void **vtable; int32_t weak; } fsh_timeout;
static pthread_mutex_t fsh_timeouts_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_timeout *fsh_timeouts = NULL;
static int64_t fsh_timeout_count = 0, fsh_timeout_capacity = 0, fsh_timeout_ids = 0, fsh_timeout_strong = 0;
static uint64_t fsh_timeout_seq = 0;
static fsh_index fsh_timeout_places = { NULL, 0, 0 };
// The timer task's wait for the next timer, and the deadline it has a wake set for.
static fsh_task *fsh_timeouts_waiter = NULL;
static int64_t fsh_timeouts_armed = INT64_MAX;
static int32_t fsh_timeouts_claimed = 0, fsh_main_returned = 0;

static int fsh_timeout_before(int64_t a, int64_t b) {
  return fsh_timeouts[a].deadline < fsh_timeouts[b].deadline || (fsh_timeouts[a].deadline == fsh_timeouts[b].deadline && fsh_timeouts[a].seq < fsh_timeouts[b].seq);
}

static void fsh_timeout_place(int64_t at) {
  fsh_index_find(&fsh_timeout_places, (uintptr_t)fsh_timeouts[at].id, 0)->value = (void *)(intptr_t)at;
}

static void fsh_timeout_swap(int64_t a, int64_t b) {
  fsh_timeout t = fsh_timeouts[a];
  fsh_timeouts[a] = fsh_timeouts[b];
  fsh_timeouts[b] = t;
  fsh_timeout_place(a);
  fsh_timeout_place(b);
}

// Moves the timer at a place up or down the heap to where it belongs.
static void fsh_timeout_settle(int64_t at) {
  while (at > 0 && fsh_timeout_before(at, (at - 1) / 2)) {
    fsh_timeout_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
  for (;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_timeout_count && fsh_timeout_before(left, least)) least = left;
    if (right < fsh_timeout_count && fsh_timeout_before(right, least)) least = right;
    if (least == at) return;
    fsh_timeout_swap(at, least);
    at = least;
  }
}

static void fsh_timeout_insert(fsh_timeout t) {
  if (fsh_timeout_count == fsh_timeout_capacity) {
    fsh_timeout_capacity = fsh_timeout_capacity ? fsh_timeout_capacity * 2 : 16;
    fsh_timeouts = realloc(fsh_timeouts, fsh_timeout_capacity * sizeof(fsh_timeout));
  }
  t.seq = ++fsh_timeout_seq;
  int64_t at = fsh_timeout_count++;
  fsh_timeouts[at] = t;
  fsh_index_put(&fsh_timeout_places, (uintptr_t)t.id, 0, (void *)(intptr_t)at);
  if (!t.weak) fsh_timeout_strong++;
  fsh_timeout_settle(at);
}

// The place in the heap of the timer with an id, or -1 once it has run or been cleared.
static int64_t fsh_timeout_find(int64_t id) {
  fsh_slot *slot = fsh_index_find(&fsh_timeout_places, (uintptr_t)id, 0);
  return slot ? (int64_t)(intptr_t)slot->value : -1;
}

static fsh_timeout fsh_timeout_take(int64_t at) {
  fsh_timeout t = fsh_timeouts[at];
  fsh_index_remove(&fsh_timeout_places, fsh_index_find(&fsh_timeout_places, (uintptr_t)t.id, 0));
  if (!t.weak) fsh_timeout_strong--;
  if (at != --fsh_timeout_count) {
    fsh_timeouts[at] = fsh_timeouts[fsh_timeout_count];
    fsh_timeout_place(at);
    fsh_timeout_settle(at);
  }
  return t;
}

// Wakes the timer task waiting for the next timer, once something it waits on changed. Called
// with the timers' lock held; the wake happens after it is let go.
static fsh_task *fsh_timeouts_changed(void) {
  fsh_task *waiter = fsh_timeouts_waiter;
  fsh_timeouts_waiter = NULL;
  return waiter;
}

static void fsh_timeouts_wake(fsh_task *waiter) {
  if (!waiter) return;
  fsh_rt_wake(waiter);
  fsh_task_release(waiter);
}

// Whether this call is the one to start the timer task, which then registers it.
int32_t fsh_rt_timeouts_claim(void) {
  fsh_timeouts_starting = __atomic_exchange_n(&fsh_timeouts_claimed, 1, __ATOMIC_ACQ_REL) == 0;
  return fsh_timeouts_starting;
}

// Registered under the tasks' lock, where its end is announced, and announced itself, for a
// main that returned between the claim and now.
void fsh_rt_timeouts_task(fsh_task *task) {
  pthread_mutex_lock(&fsh_alive_lock);
  __atomic_store_n(&fsh_timeouts_task, task, __ATOMIC_RELEASE);
  pthread_cond_broadcast(&fsh_finished);
  pthread_mutex_unlock(&fsh_alive_lock);
}

// Sets a timer for a callable, its delay at least 1 ms, giving its id.
int64_t fsh_rt_timeout_set(void *block, void **vtable, int64_t ms, int32_t repeat) {
  if (ms < 1 || ms > 2147483647) ms = 1;
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t id = ++fsh_timeout_ids;
  int64_t now = fsh_now();
  int64_t dl = ms > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + ms * 1000000;
  fsh_timeout_insert((fsh_timeout){ dl, id, repeat ? ms : 0, 0, block, vtable, 0 });
  // A timer due no sooner than the wake the timer task has set changes nothing it waits for.
  fsh_task *waiter = dl < fsh_timeouts_armed ? fsh_timeouts_changed() : NULL;
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
  return id;
}

// Marks a timer as one the program doesn't wait for.
void fsh_rt_timeout_unref(int64_t id) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t at = fsh_timeout_find(id);
  if (at >= 0 && !fsh_timeouts[at].weak) {
    fsh_timeouts[at].weak = 1;
    fsh_timeout_strong--;
  }
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
}

// Whether any timer left keeps the program running.
static int32_t fsh_timeouts_strong(void) {
  return fsh_timeout_strong > 0;
}

// Clears a timer, dropping its callable; one already run or cleared is left alone.
void fsh_rt_timeout_clear(int64_t id) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t at = fsh_timeout_find(id);
  if (at < 0) return (void)pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeout t = fsh_timeout_take(at);
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  ((void (*)(void *))t.vtable[0])(t.block);
  fsh_timeouts_wake(waiter);
}

// Polls for the next timer due, giving its callable's block and vtable in out: 1 with one, an
// interval's own kept and set again its delay from now; 2 once main has returned and no timer
// is left; 0 to wait, woken when one is due or the timers change.
int32_t fsh_rt_timeout_next(fsh_task *task, void **out) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  // Polled again, it is no longer waiting: its count as the waiter is given up, and taken anew
  // if it waits on.
  fsh_task *polled = fsh_timeouts_changed();
  int32_t result = 0;
  int64_t now = fsh_now();
  if (now >= fsh_timeouts_armed) fsh_timeouts_armed = INT64_MAX;
  if (fsh_timeout_count > 0 && fsh_timeouts[0].deadline <= now) {
    fsh_timeout t = fsh_timeout_take(0);
    out[0] = t.block;
    out[1] = t.vtable;
    if (t.every) {
      out[0] = ((void *(*)(void *))t.vtable[1])(t.block);
      t.deadline = t.every > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + t.every * 1000000;
      fsh_timeout_insert(t);
    }
    result = 1;
  } else if (!fsh_timeouts_strong() && fsh_main_returned) result = 2;
  int64_t arm = 0, armed = INT64_MAX;
  if (result == 0) {
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timeouts_waiter = task;
    arm = fsh_timeout_count > 0 && fsh_timeouts[0].deadline < fsh_timeouts_armed ? fsh_timeouts[0].deadline : 0;
    if (arm) {
      armed = fsh_timeouts_armed;
      fsh_timeouts_armed = arm;
    }
  }
  pthread_mutex_unlock(&fsh_timeouts_lock);
  if (polled) fsh_task_release(polled);
  if (arm) {
    // The later wake set before is taken out, so each earlier deadline doesn't leave one behind.
    if (armed != INT64_MAX) fsh_timer_unarm();
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timer_add(arm, task, NULL, &fsh_wake_tag);
  }
  if (result == 0) fsh_task_wait(task, "timer_loop", 0);
  return result;
}

// Main has returned: the timer task ends once no timer is left.
static void fsh_timeouts_main_returned(void) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  fsh_main_returned = 1;
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
}

// Polls a sleep, whose frame holds its state and first the delay in milliseconds, then its
// deadline: done once the deadline has passed, and until then its one timer, added at its first
// poll and never firing early, wakes the task; a poll before then from another wake waits on.
// One whose timer was cancelled (state 2) adds it again, for what is left of its delay.
int32_t fsh_rt_sleep(int64_t *frame, fsh_task *task) {
  int32_t *state = (int32_t *)frame;
  int64_t *deadline = frame + 1;
  if (*state == 2) {
    if (fsh_now() >= *deadline) return 1;
    *state = 1;
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timer_add(*deadline, task, NULL, frame);
    fsh_task_wait(task, "sleep", 0);
    return 0;
  }
  if (*state != 0) {
    if (fsh_now() >= *deadline) return 1;
    fsh_task_wait(task, "sleep", 0);
    return 0;
  }
  *state = 1;
  int64_t ms = *deadline > 0 ? *deadline : 0, now = fsh_now();
  *deadline = ms > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + ms * 1000000;
  __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
  fsh_timer_add(*deadline, task, NULL, frame);
  fsh_task_wait(task, "sleep", 0);
  return 0;
}

// One printed line is several writes; holding the stream's lock across them keeps lines from
// tasks on other threads whole.
// A line for stderr waits for what stdout holds and keeps stdout's lock while it writes, so the
// two streams keep their order and their lines whole in one pipe or file. Stdout's lock is always
// taken first.
// console.group's depth, one for the whole program as Node has one console; each line printed
// while it is above zero is held until it ends, then written indented two spaces a level.
static int64_t fsh_group_depth = 0;
static _Thread_local struct { char *at; size_t n, cap; int on; } fsh_held;

static void fsh_hold(const char *bytes, size_t n) {
  if (fsh_held.n + n > fsh_held.cap) {
    fsh_held.cap = (fsh_held.n + n) * 2;
    fsh_held.at = realloc(fsh_held.at, fsh_held.cap);
    if (!fsh_held.at) {
      fputs("out of memory\n", stderr);
      exit(101);
    }
  }
  memcpy(fsh_held.at + fsh_held.n, bytes, n);
  fsh_held.n += n;
}

// Printed bytes: held while a line is, else written.
static void fsh_print_bytes(FILE *out, const char *bytes, size_t n) {
  if (fsh_held.on) fsh_hold(bytes, n);
  else fwrite(bytes, 1, n, out);
}

void fsh_rt_print_begin(int32_t stream) {
  flockfile(stdout);
  if (stream == 2) {
    fflush(stdout);
    flockfile(stderr);
  }
  if (__atomic_load_n(&fsh_group_depth, __ATOMIC_RELAXED) > 0) {
    fsh_held.on = 1;
    fsh_held.n = 0;
  }
}

void fsh_rt_print_end(int32_t stream) {
  if (fsh_held.on) {
    fsh_held.on = 0;
    FILE *out = stream == 2 ? stderr : stdout;
    int64_t indent = 2 * __atomic_load_n(&fsh_group_depth, __ATOMIC_RELAXED);
    // Every line is indented, the newline ending the last one aside.
    for (size_t i = 0; i < fsh_held.n; i++) {
      if (i == 0 || (fsh_held.at[i - 1] == '\n')) for (int64_t k = 0; k < indent; k++) fputc(' ', out);
      fputc(fsh_held.at[i], out);
    }
  }
  if (stream == 2) funlockfile(stderr);
  funlockfile(stdout);
}

// A print's formatted part in a program that groups its output: printf's, held while a line is.
int32_t fsh_rt_print_f(int32_t stream, const char *format, ...) {
  va_list args;
  va_start(args, format);
  int32_t n;
  if (fsh_held.on) {
    va_list again;
    va_copy(again, args);
    n = vsnprintf(NULL, 0, format, args);
    char small[256];
    char *text = n < (int32_t)sizeof small ? small : malloc((size_t)n + 1);
    vsnprintf(text, (size_t)n + 1, format, again);
    va_end(again);
    fsh_hold(text, (size_t)n);
    if (text != small) free(text);
  } else n = vfprintf(stream == 2 ? stderr : stdout, format, args);
  va_end(args);
  return n;
}

// console.group (1) and console.groupEnd (-1), which past the outermost group does nothing.
void fsh_rt_console_group(int32_t by) {
  int64_t depth = __atomic_load_n(&fsh_group_depth, __ATOMIC_RELAXED);
  while (depth + by >= 0 && !__atomic_compare_exchange_n(&fsh_group_depth, &depth, depth + by, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {}
}

// A line console.time, timeEnd or count writes, through the print path so a group indents it.
static void fsh_console_line(int32_t stream, const char *text) {
  fsh_rt_print_begin(stream);
  fsh_print_bytes(stream == 2 ? stderr : stdout, text, strlen(text));
  fsh_print_bytes(stream == 2 ? stderr : stdout, "\n", 1);
  fsh_rt_print_end(stream);
}

// console.time's start times and console.count's counts, by label.
typedef struct { char *label; int64_t value; } fsh_console_entry;
typedef struct { fsh_console_entry *at; int64_t n, cap; } fsh_console_table;
static fsh_console_table fsh_console_timers, fsh_console_counts;
static pthread_mutex_t fsh_console_lock = PTHREAD_MUTEX_INITIALIZER;

static fsh_console_entry *fsh_console_find(fsh_console_table *t, const char *label) {
  for (int64_t i = 0; i < t->n; i++) if (strcmp(t->at[i].label, label) == 0) return &t->at[i];
  return NULL;
}

static fsh_console_entry *fsh_console_add(fsh_console_table *t, const char *label) {
  if (t->n == t->cap) {
    t->cap = t->cap ? t->cap * 2 : 8;
    t->at = realloc(t->at, (size_t)t->cap * sizeof(fsh_console_entry));
  }
  t->at[t->n].label = strdup(label);
  t->at[t->n].value = 0;
  return &t->at[t->n++];
}

// A label as C text: its bytes up to any NUL, which a label printed would show no further.
static char *fsh_console_label(fsh_str *s) {
  FSH_OPEN(s);
  return strndup(s->bytes, (size_t)s->length);
}

void fsh_rt_console_time(fsh_str *s) {
  char *label = fsh_console_label(s);
  pthread_mutex_lock(&fsh_console_lock);
  int fresh = fsh_console_find(&fsh_console_timers, label) == NULL;
  if (fresh) fsh_console_add(&fsh_console_timers, label)->value = fsh_now();
  pthread_mutex_unlock(&fsh_console_lock);
  if (!fresh) {
    char *line = malloc(strlen(label) + 64);
    sprintf(line, "Warning: Label '%s' already exists for console.time()", label);
    fsh_console_line(2, line);
    free(line);
  }
  free(label);
}

// A time as Node's console.timeEnd writes it: milliseconds below a second, to three places with
// trailing zeros dropped; seconds to three places below a minute; else minutes and seconds.
static void fsh_console_duration(char *out, size_t size, double ms) {
  if (ms >= 60000) {
    int64_t hours = (int64_t)(ms / 3600000), minutes = (int64_t)(ms / 60000) % 60;
    double seconds = ms / 1000 - (double)(hours * 3600 + minutes * 60);
    if (hours) snprintf(out, size, "%lld:%02lld:%06.3f (h:mm:ss.mmm)", (long long)hours, (long long)minutes, seconds);
    else snprintf(out, size, "%lld:%06.3f (m:ss.mmm)", (long long)minutes, seconds);
  } else if (ms >= 1000) snprintf(out, size, "%.3fs", ms / 1000);
  else {
    snprintf(out, size, "%.3f", ms);
    char *end = out + strlen(out);
    while (end[-1] == '0') *--end = 0;
    if (end[-1] == '.') *--end = 0;
    strcat(out, "ms");
  }
}

void fsh_rt_console_time_end(fsh_str *s) {
  char *label = fsh_console_label(s);
  pthread_mutex_lock(&fsh_console_lock);
  fsh_console_entry *e = fsh_console_find(&fsh_console_timers, label);
  int64_t start = e ? e->value : 0;
  if (e) {
    free(e->label);
    *e = fsh_console_timers.at[--fsh_console_timers.n];
  }
  pthread_mutex_unlock(&fsh_console_lock);
  char *line = malloc(strlen(label) + 96);
  if (e) {
    char took[64];
    fsh_console_duration(took, sizeof took, (double)(fsh_now() - start) / 1e6);
    sprintf(line, "%s: %s", label, took);
    fsh_console_line(1, line);
  } else {
    sprintf(line, "Warning: No such label '%s' for console.timeEnd()", label);
    fsh_console_line(2, line);
  }
  free(line);
  free(label);
}

void fsh_rt_console_count(fsh_str *s) {
  char *label = fsh_console_label(s);
  pthread_mutex_lock(&fsh_console_lock);
  fsh_console_entry *e = fsh_console_find(&fsh_console_counts, label);
  if (!e) e = fsh_console_add(&fsh_console_counts, label);
  int64_t n = ++e->value;
  pthread_mutex_unlock(&fsh_console_lock);
  char *line = malloc(strlen(label) + 32);
  sprintf(line, "%s: %lld", label, (long long)n);
  fsh_console_line(1, line);
  free(line);
  free(label);
}

// process.stdout.write and process.stderr.write go through console.log's buffers and locks, so
// what they write keeps its place among printed lines. What they write is flushed at once,
// since a pipe is fully buffered, and a program answering a reader through one, as a language
// server does, would otherwise say nothing until it exits.
void fsh_rt_stream_write(int32_t stream, const char *bytes, int64_t length) {
  fsh_rt_print_begin(stream);
  FILE *to = stream == 2 ? stderr : stdout;
  fwrite(bytes, 1, length, to);
  fflush(to);
  fsh_rt_print_end(stream);
}

// prompt's message, on stdout as process.stdout.write puts it, declared apart from it because std's
// sections and modules share one set of names.
void fsh_rt_prompt_write(const char *bytes, int64_t length) {
  fsh_rt_stream_write(1, bytes, length);
}

// A Lock's word: 0 unlocked, or the token of the thread holding it. A lock is held only for a
// synchronous callback, so a waiter spins briefly, gives its thread up a few times, then sleeps
// until the word changes. Taking a lock this thread already holds would wait forever, so it is
// refused: 1, and the caller panics.
static int32_t fsh_me(void) {
  // 0 marks an unlocked word, so a counter wrapping round skips it.
  while (!fsh_token) fsh_token = __atomic_add_fetch(&fsh_tokens, 1, __ATOMIC_RELAXED);
  return fsh_token;
}


// Whether a lock's holder is a thread's token from before it panicked. Until a thread panics
// holding a lock, which is rare, the answer needs no lock.
static int fsh_poison_holder(int32_t holder) {
  if (__atomic_load_n(&fsh_poison_count, __ATOMIC_SEQ_CST) == 0) return 0;
  pthread_mutex_lock(&fsh_poison_lock);
  int found = 0;
  for (int64_t i = 0; i < fsh_poison_count && !found; i++) found = fsh_poison_tokens[i] == holder;
  pthread_mutex_unlock(&fsh_poison_lock);
  return found;
}

// A wait on a word that held seen, which a free word never holds: early tries give the thread up,
// later ones sleep until the word changes or holder, a token or 0 for readers, is poisoned.
static void fsh_lock_pause(int32_t *word, int32_t seen, int32_t holder, int spins) {
  if (spins < 80) return (void)sched_yield();
  fsh_lock_park *p = fsh_park_of(word);
  pthread_mutex_lock(&p->lock);
  __atomic_add_fetch(&p->waiters, 1, __ATOMIC_SEQ_CST);
  while (__atomic_load_n(word, __ATOMIC_SEQ_CST) == seen && !(holder && fsh_poison_holder(holder))) pthread_cond_wait(&p->changed, &p->lock);
  __atomic_sub_fetch(&p->waiters, 1, __ATOMIC_SEQ_CST);
  pthread_mutex_unlock(&p->lock);
}

#ifndef FSH_LOCK_ORDER
// 2 when a task panicked holding the lock, which stays held, so the caller panics too.
int32_t fsh_rt_lock(int32_t *word) {
  int32_t me = fsh_me();
  if (__atomic_load_n(word, __ATOMIC_RELAXED) == me) return 1;
  for (int spins = 0;; spins++) {
    int32_t open = 0;
    if (__atomic_compare_exchange_n(word, &open, me, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
      fsh_locks_held++;
      return 0;
    }
    if (spins >= 64 && open) {
      if (fsh_poison_holder(open)) return 2;
      fsh_lock_pause(word, open, open, spins);
    }
  }
}

void fsh_rt_unlock(int32_t *word) {
  fsh_locks_held--;
  __atomic_store_n(word, 0, __ATOMIC_SEQ_CST);
  fsh_lock_wake(word);
}

// 'tryLock': takes the word only if it is free now, else 3, this thread's own hold included,
// which a wait would never see end; 2 as fsh_rt_lock gives it.
int32_t fsh_rt_try_lock(int32_t *word, const char *at) {
  (void)at;
  int32_t open = 0;
  if (__atomic_compare_exchange_n(word, &open, fsh_me(), 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    fsh_locks_held++;
    return 0;
  }
  return open != fsh_me() && fsh_poison_holder(open) ? 2 : 3;
}
#else
// Lock-order checking, in debug builds only, as Linux's lockdep does it. Each Lock and shared
// value is given an id where it is made, kept in its word while it is free as minus the id, so
// it moves with the value; a word of 0 is a lock made while compiling, given an id when first
// taken. Every "A held while B was taken" is an edge in one graph of all threads' takings, and
// a taking whose edge would close a cycle panics, naming both locks, whether or not the threads
// ever met: two tasks taking them in those orders at once would wait on each other forever.
// ponytail: ids and edges are kept for the program's life, about 24 bytes per lock ever made and
// per new pair taken together, which a debug server making a lock per request grows by.
typedef struct { int32_t to; const char *held; const char *taken; } fsh_order_edge;
typedef struct { const char *made; fsh_order_edge *edges; int32_t count, capacity; } fsh_order_lock;
static pthread_mutex_t fsh_order_mutex = PTHREAD_MUTEX_INITIALIZER;
static fsh_order_lock *fsh_order_locks = NULL;
static int32_t fsh_order_count = 0, fsh_order_capacity = 0;
// The id of the lock at each word, set as it is taken, so a thread waiting on a held lock, whose
// word holds its holder's token, knows which lock it waits on. Open addressing; never shrinks.
typedef struct { int32_t *word; int32_t id; } fsh_order_slot;
static fsh_order_slot *fsh_order_words = NULL;
static int64_t fsh_order_used = 0, fsh_order_size = 0;

static void *fsh_order_grow(void *p, size_t n) {
  void *q = realloc(p, n);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

// A new lock's id, from 1; made is its "panicked at" line, or null for one made while compiling.
static int32_t fsh_order_new(const char *made) {
  if (fsh_order_count == fsh_order_capacity) {
    fsh_order_capacity = fsh_order_capacity ? fsh_order_capacity * 2 : 64;
    fsh_order_locks = fsh_order_grow(fsh_order_locks, (size_t)fsh_order_capacity * sizeof *fsh_order_locks);
  }
  fsh_order_locks[fsh_order_count] = (fsh_order_lock){ made, NULL, 0, 0 };
  return ++fsh_order_count;
}

// The word a new lock starts with: minus its id.
int32_t fsh_rt_lock_new(const char *made) {
  pthread_mutex_lock(&fsh_order_mutex);
  int32_t id = fsh_order_new(made);
  pthread_mutex_unlock(&fsh_order_mutex);
  return -id;
}

static uint64_t fsh_order_hash(int32_t *word) {
  return ((uint64_t)(uintptr_t)word >> 2) * 0x9E3779B97F4A7C15ull;
}

static fsh_order_slot *fsh_order_find(int32_t *word) {
  uint64_t i = fsh_order_hash(word) & (uint64_t)(fsh_order_size - 1);
  while (fsh_order_words[i].word && fsh_order_words[i].word != word) i = (i + 1) & (uint64_t)(fsh_order_size - 1);
  return &fsh_order_words[i];
}

static void fsh_order_place(int32_t *word, int32_t id) {
  if ((fsh_order_used + 1) * 2 > fsh_order_size) {
    fsh_order_slot *old = fsh_order_words;
    int64_t size = fsh_order_size;
    fsh_order_size = size ? size * 2 : 256;
    fsh_order_words = calloc((size_t)fsh_order_size, sizeof *fsh_order_words);
    if (!fsh_order_words) fsh_order_grow(NULL, (size_t)-1);
    for (int64_t i = 0; i < size; i++) if (old[i].word) *fsh_order_find(old[i].word) = old[i];
    free(old);
  }
  fsh_order_slot *slot = fsh_order_find(word);
  if (!slot->word) fsh_order_used++;
  slot->word = word;
  slot->id = id;
}

// Where a "panicked at <place>:" line points, as "<place>".
static int fsh_order_place_length(const char *line) {
  return (int)strlen(line) - 12 - 2;
}

// "the lock made at <place>", or how a lock made while compiling is named.
static void fsh_order_name(char **out, size_t *left, int32_t id) {
  const char *made = fsh_order_locks[id - 1].made;
  int n = made ? snprintf(*out, *left, "the lock made at %.*s", fsh_order_place_length(made), made + 12) : snprintf(*out, *left, "a lock made while compiling");
  if (n < 0 || (size_t)n >= *left) n = (int)*left - 1;
  *out += n;
  *left -= (size_t)n;
}

static void fsh_order_text(char **out, size_t *left, const char *text) {
  int n = snprintf(*out, *left, "%s", text);
  if (n < 0 || (size_t)n >= *left) n = (int)*left - 1;
  *out += n;
  *left -= (size_t)n;
}

static void fsh_order_at(char **out, size_t *left, const char *at) {
  int n = at ? snprintf(*out, *left, "%.*s", fsh_order_place_length(at), at + 12) : snprintf(*out, *left, "a place not known");
  if (n < 0 || (size_t)n >= *left) n = (int)*left - 1;
  *out += n;
  *left -= (size_t)n;
}

// Whether the graph already has from -> to.
static int fsh_order_has(int32_t from, int32_t to) {
  fsh_order_lock *l = &fsh_order_locks[from - 1];
  for (int32_t i = 0; i < l->count; i++) if (l->edges[i].to == to) return 1;
  return 0;
}

// A path from -> ... -> to, as the edge each lock on it was reached by, or 0 when there is none.
static int fsh_order_path(int32_t from, int32_t to, const fsh_order_edge **via) {
  int32_t *stack = fsh_order_grow(NULL, (size_t)fsh_order_count * sizeof(int32_t));
  int32_t depth = 0;
  for (int32_t i = 0; i < fsh_order_count; i++) via[i] = NULL;
  static const fsh_order_edge start = { 0, NULL, NULL };
  via[from - 1] = &start;
  stack[depth++] = from;
  int found = 0;
  while (depth > 0 && !found) {
    fsh_order_lock *l = &fsh_order_locks[stack[--depth] - 1];
    for (int32_t i = 0; i < l->count; i++) {
      int32_t next = l->edges[i].to;
      if (via[next - 1]) continue;
      via[next - 1] = &l->edges[i];
      if (next == to) {
        found = 1;
        break;
      }
      stack[depth++] = next;
    }
  }
  free(stack);
  return found;
}

// Panics, taking lock id at at while holding the lock of h, as the path from id to h's lock
// says something took them the other way round.
static void fsh_order_refuse(int32_t id, const char *at, const fsh_order_held *h, const fsh_order_edge **via) {
  // The path, read back from h's lock to id.
  int32_t chain[64];
  int32_t n = 0;
  for (int32_t at_id = h->id; at_id != id && n < 64; ) {
    chain[n++] = at_id;
    const fsh_order_edge *e = via[at_id - 1];
    int32_t back = 0;
    for (int32_t i = 0; i < fsh_order_count && !back; i++) {
      fsh_order_lock *l = &fsh_order_locks[i];
      if (e >= l->edges && e < l->edges + l->count) back = i + 1;
    }
    at_id = back;
  }
  chain[n++] = id;
  size_t size = 4096;
  char *message = fsh_order_grow(NULL, size);
  char *out = message;
  size_t left = size;
  int w = snprintf(out, left, "%s", at ? at : "panicked at a place not known:\n");
  out += w;
  left -= (size_t)w;
  fsh_order_text(&out, &left, "lock order inversion: this takes ");
  fsh_order_name(&out, &left, id);
  fsh_order_text(&out, &left, " while holding ");
  fsh_order_name(&out, &left, h->id);
  fsh_order_text(&out, &left, ", taken at ");
  fsh_order_at(&out, &left, h->at);
  fsh_order_text(&out, &left, ", but before");
  // chain runs from id back up to h's lock reversed: chain[n - 1] is id, chain[0] h's lock.
  for (int32_t i = n - 1; i > 0; i--) {
    const fsh_order_edge *e = via[chain[i - 1] - 1];
    fsh_order_text(&out, &left, i == n - 1 ? " " : ", and ");
    fsh_order_name(&out, &left, chain[i]);
    fsh_order_text(&out, &left, " was held, taken at ");
    fsh_order_at(&out, &left, e->held);
    fsh_order_text(&out, &left, ", while ");
    fsh_order_name(&out, &left, chain[i - 1]);
    fsh_order_text(&out, &left, " was taken at ");
    fsh_order_at(&out, &left, e->taken);
  }
  fsh_order_text(&out, &left, "; two tasks taking them in these orders at once would wait on each other forever, so take them in one order everywhere\n");
  pthread_mutex_unlock(&fsh_order_mutex);
  fsh_rt_panic(message);
}

// Records this thread's held locks as held while lock id is taken at at, under the mutex,
// panicking instead if one of those edges would close a cycle.
static void fsh_order_check(int32_t id, const char *at) {
  const fsh_order_edge **via = NULL;
  for (int32_t i = 0; i < fsh_order_depth; i++) {
    const fsh_order_held *h = &fsh_order_stack[i];
    if (h->id == id || fsh_order_has(h->id, id)) continue;
    if (!via) via = fsh_order_grow(NULL, (size_t)fsh_order_count * sizeof *via);
    if (fsh_order_path(id, h->id, via)) fsh_order_refuse(id, at, h, via);
    fsh_order_lock *l = &fsh_order_locks[h->id - 1];
    if (l->count == l->capacity) {
      l->capacity = l->capacity ? l->capacity * 2 : 4;
      l->edges = fsh_order_grow(l->edges, (size_t)l->capacity * sizeof *l->edges);
    }
    l->edges[l->count++] = (fsh_order_edge){ id, h->at, at };
  }
  free(via);
}

// Takes a Lock's word as fsh_rt_lock does, at at, a "panicked at" line, first checking the
// order it is taken in against every other taking of the program's.
int32_t fsh_rt_lock_at(int32_t *word, const char *at) {
  int32_t me = fsh_me();
  if (__atomic_load_n(word, __ATOMIC_RELAXED) == me) return 1;
  int checked = 0;
  for (int spins = 0;; spins++) {
    int32_t seen = __atomic_load_n(word, __ATOMIC_ACQUIRE);
    if (seen <= 0) {
      pthread_mutex_lock(&fsh_order_mutex);
      // A word of 0 is given its id by whoever first takes it, here under the mutex.
      int32_t id = seen < 0 ? -seen : fsh_order_new(NULL);
      if (!checked) fsh_order_check(id, at);
      checked = 1;
      fsh_order_place(word, id);
      pthread_mutex_unlock(&fsh_order_mutex);
      if (__atomic_compare_exchange_n(word, &seen, me, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        if (fsh_order_depth == fsh_order_room) {
          fsh_order_room = fsh_order_room ? fsh_order_room * 2 : 8;
          fsh_order_stack = fsh_order_grow(fsh_order_stack, (size_t)fsh_order_room * sizeof *fsh_order_stack);
        }
        fsh_order_stack[fsh_order_depth++] = (fsh_order_held){ word, -id, id, at };
        fsh_locks_held++;
        return 0;
      }
      continue;
    }
    if (!checked) {
      // Held by another thread: the lock it waits on is known by its word, so a cycle that
      // would leave both threads waiting is reported rather than waited out.
      pthread_mutex_lock(&fsh_order_mutex);
      fsh_order_slot *slot = fsh_order_size ? fsh_order_find(word) : NULL;
      if (slot && slot->word) {
        fsh_order_check(slot->id, at);
        checked = 1;
      }
      pthread_mutex_unlock(&fsh_order_mutex);
    }
    if (spins >= 64) {
      if (fsh_poison_holder(seen)) return 2;
      fsh_lock_pause(word, seen, seen, spins);
    }
  }
}

int32_t fsh_rt_lock(int32_t *word) {
  return fsh_rt_lock_at(word, NULL);
}

// Gives the word back what it held while free, its id.
void fsh_rt_unlock(int32_t *word) {
  fsh_locks_held--;
  int32_t free_word = 0;
  for (int32_t i = fsh_order_depth - 1; i >= 0; i--) {
    if (fsh_order_stack[i].word != word) continue;
    free_word = fsh_order_stack[i].free;
    fsh_order_stack[i] = fsh_order_stack[--fsh_order_depth];
    break;
  }
  __atomic_store_n(word, free_word, __ATOMIC_SEQ_CST);
  fsh_lock_wake(word);
}

// 'tryLock' as fsh_rt_lock_at takes it, but only if the word is free now, else 3. A try never
// waits, so its own taking can't close a cycle and isn't checked; what is taken while it is held
// is, as at any taking.
int32_t fsh_rt_try_lock(int32_t *word, const char *at) {
  int32_t me = fsh_me();
  int32_t seen = __atomic_load_n(word, __ATOMIC_ACQUIRE);
  if (seen > 0) return seen != me && fsh_poison_holder(seen) ? 2 : 3;
  pthread_mutex_lock(&fsh_order_mutex);
  int32_t id = seen < 0 ? -seen : fsh_order_new(NULL);
  fsh_order_place(word, id);
  pthread_mutex_unlock(&fsh_order_mutex);
  if (!__atomic_compare_exchange_n(word, &seen, me, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) return 3;
  if (fsh_order_depth == fsh_order_room) {
    fsh_order_room = fsh_order_room ? fsh_order_room * 2 : 8;
    fsh_order_stack = fsh_order_grow(fsh_order_stack, (size_t)fsh_order_room * sizeof *fsh_order_stack);
  }
  fsh_order_stack[fsh_order_depth++] = (fsh_order_held){ word, -id, id, at };
  fsh_locks_held++;
  return 0;
}
#endif

// An RwLock's word: 0 free, n > 0 held by n readers, or minus the token of the thread writing.
// A writer waiting for readers to leave sets FSH_WRITER_WAITING beside their count, and new
// readers wait behind it, so a stream of overlapping reads can't starve an update. A thread
// already reading the same lock still enters, so a read nested in a read never waits on a
// writer that waits on it. The same 1 and 2 as a Lock's: a lock this thread already holds the
// conflicting side of, and a writer that panicked.
#define FSH_WRITER_WAITING 0x40000000

static int fsh_reads(int32_t *word) {
  for (int64_t i = 0; i < fsh_reading_count; i++) if (fsh_reading[i] == word) return 1;
  return 0;
}

int32_t fsh_rt_read_lock(int32_t *word) {
  int32_t me = fsh_me();
  if (__atomic_load_n(word, __ATOMIC_RELAXED) == -me) return 1;
  int nested = fsh_reads(word);
  for (int spins = 0;; spins++) {
    int32_t seen = __atomic_load_n(word, __ATOMIC_RELAXED);
    if (seen >= 0 && (nested || !(seen & FSH_WRITER_WAITING))) {
      if (__atomic_compare_exchange_n(word, &seen, seen + 1, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) break;
    } else if (spins >= 64) {
      if (seen < 0 && fsh_poison_holder(-seen)) return 2;
      fsh_lock_pause(word, seen, seen < 0 ? -seen : 0, spins);
    }
  }
  if (fsh_reading_count == fsh_reading_capacity) {
    fsh_reading_capacity = fsh_reading_capacity ? fsh_reading_capacity * 2 : 8;
    fsh_reading = realloc(fsh_reading, fsh_reading_capacity * sizeof(int32_t *));
  }
  fsh_reading[fsh_reading_count++] = word;
  fsh_locks_held++;
  return 0;
}

// Reads end innermost first: a read's callback can't await, so they never interleave.
void fsh_rt_read_unlock(int32_t *word) {
  fsh_reading_count--;
  fsh_locks_held--;
  __atomic_sub_fetch(word, 1, __ATOMIC_SEQ_CST);
  fsh_lock_wake(word);
}

// Taking the word clears the waiting mark; another waiting writer sets it again on its next try.
int32_t fsh_rt_write_lock(int32_t *word) {
  int32_t me = fsh_me();
  if (__atomic_load_n(word, __ATOMIC_RELAXED) == -me || fsh_reads(word)) return 1;
  for (int spins = 0;; spins++) {
    int32_t seen = __atomic_load_n(word, __ATOMIC_RELAXED);
    if (seen == 0 || seen == FSH_WRITER_WAITING) {
      if (__atomic_compare_exchange_n(word, &seen, -me, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        fsh_locks_held++;
        return 0;
      }
    } else if (seen > 0 && !(seen & FSH_WRITER_WAITING)) {
      __atomic_compare_exchange_n(word, &seen, seen | FSH_WRITER_WAITING, 1, __ATOMIC_RELAXED, __ATOMIC_RELAXED);
    } else if (spins >= 64) {
      if (seen < 0 && fsh_poison_holder(-seen)) return 2;
      fsh_lock_pause(word, seen, seen < 0 ? -seen : 0, spins);
    }
  }
}

// 'tryLock' on an RwLock: its write side only if nobody reads or writes now, else 3.
int32_t fsh_rt_try_write_lock(int32_t *word, const char *at) {
  (void)at;
  int32_t me = fsh_me();
  if (fsh_reads(word)) return 3;
  int32_t seen = __atomic_load_n(word, __ATOMIC_RELAXED);
  if ((seen == 0 || seen == FSH_WRITER_WAITING) && __atomic_compare_exchange_n(word, &seen, -me, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    fsh_locks_held++;
    return 0;
  }
  return seen < 0 && seen != -me && fsh_poison_holder(-seen) ? 2 : 3;
}

// A shared value's block: its count, then a Lock's word and the value. Made with one count.
void *fsh_rt_shared_new(int64_t size) {
  int64_t *block = fsh_rt_alloc(size);
  block[0] = 1;
  *(int32_t *)(block + 1) = 0;
  return block;
}

void fsh_rt_shared_retain(int64_t *block) {
  if (block) __atomic_fetch_add(block, 1, __ATOMIC_RELAXED);
}

// Gives up a count: whether it was the last, so the caller drops the value and frees the block.
// A handle moved out of its slot leaves null, which holds no count.
int32_t fsh_rt_shared_release(int64_t *block) {
  return block && __atomic_sub_fetch(block, 1, __ATOMIC_ACQ_REL) == 0;
}

// An Rc's block: its strong and weak counts, then a Lock's word and the value. One thread owns
// every handle to it, so the counts change without atomics. The strong handles hold one weak
// count between them, so the block outlives the value until the last Weak lets go.
void *fsh_rt_rc_new(int64_t size) {
  int64_t *block = fsh_rt_alloc(size);
  block[0] = 1;
  block[1] = 1;
  *(int32_t *)(block + 2) = 0;
  return block;
}

void fsh_rt_rc_retain(int64_t *block) {
  if (block) block[0]++;
}

// Whether that was the last strong count, so the caller drops the value, then the weak count.
int32_t fsh_rt_rc_release(int64_t *block) {
  return block && --block[0] == 0;
}

void fsh_rt_weak_retain(int64_t *block) {
  if (block) block[1]++;
}

// A Weak made with nothing to reach, or moved out of its slot, is null and holds no count.
void fsh_rt_weak_release(int64_t *block) {
  if (block && --block[1] == 0) fsh_rt_free(block);
}

// An Rc's word counts the reads running on its value, or is -1 while an update changes it.
// Reads nest; a read under an update, or an update under either, is refused with 1 or 2, which
// the caller turns into a panic, as RefCell's borrow flag does.
int32_t fsh_rt_rc_read(int32_t *word) {
  if (*word < 0) return 1;
  ++*word;
  return 0;
}

void fsh_rt_rc_read_end(int32_t *word) {
  --*word;
}

int32_t fsh_rt_rc_write(int32_t *word) {
  if (*word != 0) return *word < 0 ? 1 : 2;
  *word = -1;
  return 0;
}

void fsh_rt_rc_write_end(int32_t *word) {
  *word = 0;
}

// The block with a new strong count while its value is alive, or null.
void *fsh_rt_rc_upgrade(int64_t *block) {
  if (!block || block[0] == 0) return 0;
  block[0]++;
  return block;
}

// Waits on a semaphore, a channel or a signal, oldest first, each holding a count on its task. A
// task waits once for each of its futures waiting, which the tag tells apart: the future's frame,
// or for a signal its waiting flag. A semaphore's waiter also has how many slots it waits for.
typedef struct fsh_waiter { fsh_task *task; void *tag; struct fsh_waiter *prev, *next; int64_t need; } fsh_waiter;

// A line of waiters, oldest first, and an index of them by task and tag, so joining it, leaving
// it and taking the oldest each cost the same however long it is.
typedef struct { fsh_waiter *head, *tail; fsh_index index; } fsh_waiters;
#define FSH_NO_WAITERS ((fsh_waiters){ NULL, NULL, { NULL, 0, 0 } })

// Takes a waiter out of the line and frees it, giving its task, whose count passes to the caller.
static fsh_task *fsh_waiter_out(fsh_waiters *w, fsh_waiter *n, fsh_slot *slot) {
  fsh_index_remove(&w->index, slot ? slot : fsh_index_find(&w->index, (uintptr_t)n->task, (uintptr_t)n->tag));
  if (n->prev) n->prev->next = n->next;
  else w->head = n->next;
  if (n->next) n->next->prev = n->prev;
  else w->tail = n->prev;
  fsh_task *t = n->task;
  fsh_rt_free(n);
  return t;
}

// A future already waiting stays where it is: a wake it didn't wait for, from a timer, an abort
// or another future of its task, polls it again, and a second place in line would swallow a wake
// meant for the next.
static void fsh_wait_on(fsh_waiters *w, fsh_task *t, void *tag) {
  if (fsh_index_find(&w->index, (uintptr_t)t, (uintptr_t)tag)) return;
  fsh_waiter *n = fsh_rt_alloc(sizeof(fsh_waiter));
  *n = (fsh_waiter){ t, tag, w->tail, NULL };
  if (w->tail) w->tail->next = n;
  else w->head = n;
  w->tail = n;
  fsh_index_put(&w->index, (uintptr_t)t, (uintptr_t)tag, n);
  __atomic_fetch_add(&t->refs, 1, __ATOMIC_RELAXED);
}

// The oldest waiter's task, taken off the list, for the caller to wake once its lock is released.
static fsh_task *fsh_next_waiter(fsh_waiters *w) {
  return w->head ? fsh_waiter_out(w, w->head, NULL) : NULL;
}

static void fsh_wake_waiter(fsh_task *t) {
  if (!t) return;
  fsh_rt_wake(t);
  fsh_task_release(t);
}

// Takes a future's wait off a list, for the caller to release its task once its lock is
// released; NULL when it isn't there, as when a wake already took it off.
static fsh_task *fsh_unwait(fsh_waiters *w, fsh_task *t, void *tag) {
  fsh_slot *slot = fsh_index_find(&w->index, (uintptr_t)t, (uintptr_t)tag);
  return slot ? fsh_waiter_out(w, slot->value, slot) : NULL;
}

// The whole line, taken out under the lock and left empty, for fsh_waiters_wake to wake or
// release once the lock is let go.
static fsh_waiter *fsh_waiters_take(fsh_waiters *w) {
  fsh_waiter *line = w->head;
  fsh_index_free(&w->index);
  *w = FSH_NO_WAITERS;
  return line;
}

static void fsh_waiters_wake(fsh_waiter *line, int32_t wake) {
  while (line) {
    fsh_waiter *next = line->next;
    if (wake) fsh_wake_waiter(line->task);
    else fsh_task_release(line->task);
    fsh_rt_free(line);
    line = next;
  }
}

static void fsh_waiters_free(fsh_waiters *w) {
  fsh_waiters_wake(fsh_waiters_take(w), 0);
}

// A semaphore's block: its count, its lock, the slots free, and the tasks waiting for one.
typedef struct { int64_t count; pthread_mutex_t lock; int64_t permits; fsh_waiters waiting; } fsh_semaphore;

fsh_semaphore *fsh_rt_semaphore_new(int64_t permits) {
  fsh_semaphore *s = fsh_rt_alloc(sizeof(fsh_semaphore));
  s->count = 1;
  pthread_mutex_init(&s->lock, NULL);
  s->permits = permits;
  s->waiting = FSH_NO_WAITERS;
  return s;
}

// Another count on a semaphore's or a channel's block, both of which start with theirs.
void fsh_rt_block_retain(int64_t *block) {
  if (block) __atomic_fetch_add(block, 1, __ATOMIC_RELAXED);
}

void fsh_rt_semaphore_release(fsh_semaphore *s) {
  if (!s || __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_waiters_free(&s->waiting);
  pthread_mutex_destroy(&s->lock);
  fsh_rt_free(s);
}

int64_t fsh_rt_semaphore_available(fsh_semaphore *s) {
  pthread_mutex_lock(&s->lock);
  int64_t free = s->permits;
  pthread_mutex_unlock(&s->lock);
  return free;
}

// A Permit's block: its own count, so copies the compiler makes share its slots, its semaphore,
// on which it holds a count, and how many slots it holds.
typedef struct { int64_t count; fsh_semaphore *semaphore; int64_t slots; } fsh_permit;

// With the lock held: takes off the line, oldest first, each waiter the free slots cover, counting
// what each waits for against them and passing over one they don't, for fsh_semaphore_wake to
// wake once the lock is released. A waiter that asks for more than is free lets those behind it
// that fit go first, so no slot sits free while a waiter it covers sleeps.
static fsh_task **fsh_semaphore_due(fsh_semaphore *s) {
  int64_t left = s->permits, n = 0;
  for (fsh_waiter *w = s->waiting.head; w; w = w->next) {
    if (w->need <= left) {
      left -= w->need;
      n++;
    }
  }
  if (n == 0) return NULL;
  fsh_task **due = fsh_rt_alloc((n + 1) * sizeof *due);
  left = s->permits;
  n = 0;
  for (fsh_waiter *w = s->waiting.head, *next; w; w = next) {
    next = w->next;
    if (w->need <= left) {
      left -= w->need;
      due[n++] = fsh_waiter_out(&s->waiting, w, NULL);
    }
  }
  due[n] = NULL;
  return due;
}

static void fsh_semaphore_wake(fsh_task **due) {
  if (!due) return;
  for (fsh_task **t = due; *t; t++) fsh_wake_waiter(*t);
  fsh_rt_free(due);
}

// Polls 'acquire()' and 'acquireMany(slots)': takes the slots together, giving a new Permit
// through out, or waits.
int32_t fsh_rt_semaphore_acquire(fsh_semaphore *s, int64_t slots, fsh_task *task, fsh_permit **out, void *tag) {
  pthread_mutex_lock(&s->lock);
  int32_t taken = s->permits >= slots;
  // One taking its slots while still in line, woken for another of its task's futures, leaves the
  // line, so a later wake goes to a waiter still there.
  fsh_task *mine = taken ? fsh_unwait(&s->waiting, task, tag) : NULL;
  fsh_task **due = NULL;
  if (taken) s->permits -= slots;
  else {
    fsh_wait_on(&s->waiting, task, tag);
    fsh_slot *slot = fsh_index_find(&s->waiting.index, (uintptr_t)task, (uintptr_t)tag);
    if (slot) ((fsh_waiter *)slot->value)->need = slots;
    // Woken for slots another took first, it passes the wake on to waiters the free slots cover.
    due = fsh_semaphore_due(s);
  }
  pthread_mutex_unlock(&s->lock);
  if (mine) fsh_task_release(mine);
  fsh_semaphore_wake(due);
  if (!taken) {
    fsh_task_wait(task, "semaphore", 0);
    return 0;
  }
  fsh_rt_block_retain(&s->count);
  fsh_permit *p = fsh_rt_alloc(sizeof(fsh_permit));
  p->count = 1;
  p->semaphore = s;
  p->slots = slots;
  *out = p;
  return 1;
}

// 'tryAcquire()': a new Permit of one slot if one is free now, or NULL.
fsh_permit *fsh_rt_semaphore_try_acquire(fsh_semaphore *s) {
  pthread_mutex_lock(&s->lock);
  int32_t taken = s->permits >= 1;
  if (taken) s->permits--;
  pthread_mutex_unlock(&s->lock);
  if (!taken) return NULL;
  fsh_rt_block_retain(&s->count);
  fsh_permit *p = fsh_rt_alloc(sizeof(fsh_permit));
  p->count = 1;
  p->semaphore = s;
  p->slots = 1;
  return p;
}

// An aborted 'acquire' leaves the waiters. One a release already woke passes that wake on, so
// the slots it would have taken aren't left with nobody coming for them.
void fsh_rt_semaphore_leave(fsh_semaphore *s, fsh_task *task, void *tag) {
  pthread_mutex_lock(&s->lock);
  fsh_task *mine = fsh_unwait(&s->waiting, task, tag);
  fsh_task **due = !mine ? fsh_semaphore_due(s) : NULL;
  pthread_mutex_unlock(&s->lock);
  if (mine) fsh_task_release(mine);
  fsh_semaphore_wake(due);
}

// 'addPermits(slots)': more slots, waking the waiters they cover.
void fsh_rt_semaphore_add(fsh_semaphore *s, int64_t slots) {
  pthread_mutex_lock(&s->lock);
  s->permits += slots;
  fsh_task **due = fsh_semaphore_due(s);
  pthread_mutex_unlock(&s->lock);
  fsh_semaphore_wake(due);
}

// Drops a count on a Permit; the last gives its slots back, waking the waiters they cover.
void fsh_rt_permit_drop(fsh_permit *p) {
  if (!p || __atomic_sub_fetch(&p->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_semaphore *s = p->semaphore;
  int64_t slots = p->slots;
  fsh_rt_free(p);
  fsh_rt_semaphore_add(s, slots);
  fsh_rt_semaphore_release(s);
}

// A channel's block: its count, its lock, a ring of up to capacity values of size bytes each,
// whether it is closed, the function dropping a value it still holds, and the tasks waiting to
// send and to receive.
typedef struct {
  int64_t count;
  pthread_mutex_t lock;
  int64_t capacity, size, head, length;
  int32_t closed;
  char *ring;
  void (*drop)(void *);
  fsh_waiters senders, receivers;
} fsh_channel;

fsh_channel *fsh_rt_channel_new(int64_t capacity, int64_t size, void (*drop)(void *)) {
  fsh_channel *c = fsh_rt_alloc(sizeof(fsh_channel));
  c->count = 1;
  pthread_mutex_init(&c->lock, NULL);
  c->capacity = capacity;
  c->size = size;
  c->head = c->length = 0;
  c->closed = 0;
  c->ring = fsh_rt_alloc(capacity * (size > 0 ? size : 1));
  c->drop = drop;
  c->senders = c->receivers = FSH_NO_WAITERS;
  return c;
}

void fsh_rt_channel_release(fsh_channel *c) {
  if (!c || __atomic_sub_fetch(&c->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  for (int64_t i = 0; i < c->length; i++) c->drop(c->ring + (c->head + i) % c->capacity * c->size);
  fsh_rt_free(c->ring);
  fsh_waiters_free(&c->senders);
  fsh_waiters_free(&c->receivers);
  pthread_mutex_destroy(&c->lock);
  fsh_rt_free(c);
}

// Polls 'send(v)': moves the value in, leaving its slot empty, and wakes a receiver; or waits
// while the ring is full. 3 when the channel is closed, for the caller's panic.
int32_t fsh_rt_channel_send(fsh_channel *c, void *value, fsh_task *task, void *tag) {
  pthread_mutex_lock(&c->lock);
  if (c->closed) {
    pthread_mutex_unlock(&c->lock);
    return 3;
  }
  if (c->length == c->capacity) {
    fsh_wait_on(&c->senders, task, tag);
    pthread_mutex_unlock(&c->lock);
    fsh_task_wait(task, "channel.send", 0);
    return 0;
  }
  memcpy(c->ring + (c->head + c->length) % c->capacity * c->size, value, c->size);
  memset(value, 0, c->size);
  c->length++;
  // A send done while still in line leaves it, as an acquire does.
  fsh_task *mine = fsh_unwait(&c->senders, task, tag);
  fsh_task *next = fsh_next_waiter(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  if (mine) fsh_task_release(mine);
  fsh_wake_waiter(next);
  return 1;
}

// Polls 'receive()': moves the oldest value out and wakes a sender, gives 2 with nothing once
// the channel is closed and empty, or waits.
int32_t fsh_rt_channel_receive(fsh_channel *c, void *out, fsh_task *task, void *tag) {
  pthread_mutex_lock(&c->lock);
  if (c->length == 0) {
    int32_t closed = c->closed;
    if (closed) memset(out, 0, c->size);
    else fsh_wait_on(&c->receivers, task, tag);
    pthread_mutex_unlock(&c->lock);
    if (!closed) fsh_task_wait(task, "channel.receive", 0);
    return closed ? 2 : 0;
  }
  memcpy(out, c->ring + c->head * c->size, c->size);
  c->head = (c->head + 1) % c->capacity;
  c->length--;
  // A receive done while still in line leaves it, as an acquire does.
  fsh_task *mine = fsh_unwait(&c->receivers, task, tag);
  fsh_task *next = fsh_next_waiter(&c->senders);
  pthread_mutex_unlock(&c->lock);
  if (mine) fsh_task_release(mine);
  fsh_wake_waiter(next);
  return 1;
}

// 'trySend(v)': moves the value in and wakes a receiver, as a send does, giving 1; or leaves it
// where it is, giving 0, while the ring is full or the channel is closed.
int32_t fsh_rt_channel_try_send(fsh_channel *c, void *value) {
  pthread_mutex_lock(&c->lock);
  if (c->closed || c->length == c->capacity) {
    pthread_mutex_unlock(&c->lock);
    return 0;
  }
  memcpy(c->ring + (c->head + c->length) % c->capacity * c->size, value, c->size);
  c->length++;
  fsh_task *next = fsh_next_waiter(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  fsh_wake_waiter(next);
  return 1;
}

// 'tryReceive()': moves the oldest value out and wakes a sender, giving 1, or 0 when it holds none.
int32_t fsh_rt_channel_try_receive(fsh_channel *c, void *out) {
  pthread_mutex_lock(&c->lock);
  if (c->length == 0) {
    pthread_mutex_unlock(&c->lock);
    return 0;
  }
  memcpy(out, c->ring + c->head * c->size, c->size);
  c->head = (c->head + 1) % c->capacity;
  c->length--;
  fsh_task *next = fsh_next_waiter(&c->senders);
  pthread_mutex_unlock(&c->lock);
  fsh_wake_waiter(next);
  return 1;
}

// An aborted 'send' or 'receive' leaves the waiters, passing on a wake it already took.
void fsh_rt_channel_leave(fsh_channel *c, fsh_task *task, void *tag) {
  pthread_mutex_lock(&c->lock);
  fsh_task *mine = fsh_unwait(&c->receivers, task, tag);
  if (!mine) mine = fsh_unwait(&c->senders, task, tag);
  fsh_task *receiver = !mine && c->length > 0 ? fsh_next_waiter(&c->receivers) : NULL;
  fsh_task *sender = !mine && c->length < c->capacity ? fsh_next_waiter(&c->senders) : NULL;
  pthread_mutex_unlock(&c->lock);
  if (mine) fsh_task_release(mine);
  fsh_wake_waiter(receiver);
  fsh_wake_waiter(sender);
}

// A promise's resolve or reject: moves the value in and closes the channel, waking its receiver,
// unless an earlier settle closed it; 0 then, leaving the value for the caller to drop.
int32_t fsh_rt_channel_settle(fsh_channel *c, void *value) {
  pthread_mutex_lock(&c->lock);
  if (c->closed || c->length == c->capacity) {
    pthread_mutex_unlock(&c->lock);
    return 0;
  }
  memcpy(c->ring + (c->head + c->length) % c->capacity * c->size, value, c->size);
  c->length++;
  c->closed = 1;
  fsh_waiter *receivers = fsh_waiters_take(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  fsh_waiters_wake(receivers, 1);
  return 1;
}

// Closes a channel: what it holds can still be received, and every task waiting is woken to
// see it closed.
void fsh_rt_channel_close(fsh_channel *c) {
  pthread_mutex_lock(&c->lock);
  c->closed = 1;
  fsh_waiter *senders = fsh_waiters_take(&c->senders), *receivers = fsh_waiters_take(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  fsh_waiters_wake(senders, 1);
  fsh_waiters_wake(receivers, 1);
}

// An abort signal's block, shared by its controller and every signal handle: its count, its lock,
// whether it has aborted, and the tasks waiting on it to. An 'AbortSignal.any' signal also holds a
// count on each of its sources, and each source lists it, uncounted, among the dependents its
// abort aborts: a dependent leaves those lists when it is freed, so a long-lived source doesn't
// keep every signal ever combined with it. A dependent knows its place in each source's list,
// under that source's lock, so leaving it is a swap with the last.
struct fsh_signal;
typedef struct { struct fsh_signal *signal; int64_t source; } fsh_dep;
typedef struct { void *block; void **vtable; int32_t handler; } fsh_listener;
typedef struct fsh_signal {
  int64_t count; pthread_mutex_t lock; int32_t aborted; fsh_waiters waiting;
  fsh_dep *deps; int64_t ndeps, capdeps; struct fsh_signal **sources; int64_t *places; int64_t nsources;
  // Why it aborted, as abort(reason) gave it or a source passed it on: NULL for the default.
  fsh_str *reason;
  // The callables addEventListener and onabort gave it, each run once as it aborts; at most one is
  // the onabort handler.
  fsh_listener *listeners; int64_t nlisteners, caplisteners;
} fsh_signal;

fsh_signal *fsh_rt_signal_new(void) {
  fsh_signal *s = fsh_rt_alloc(sizeof(fsh_signal));
  s->count = 1;
  pthread_mutex_init(&s->lock, NULL);
  s->aborted = 0;
  s->waiting = FSH_NO_WAITERS;
  s->deps = NULL;
  s->sources = NULL;
  s->places = NULL;
  s->ndeps = s->capdeps = s->nsources = 0;
  s->reason = NULL;
  s->listeners = NULL;
  s->nlisteners = s->caplisteners = 0;
  return s;
}

static void fsh_listeners_drop(fsh_listener *ls, int64_t n) {
  for (int64_t i = 0; i < n; i++) ((void (*)(void *))ls[i].vtable[0])(ls[i].block);
  fsh_rt_free(ls);
}

// Runs each listener taken from an aborted signal, in the order given, then drops it.
static void fsh_listeners_run(fsh_listener *ls, int64_t n) {
  for (int64_t i = 0; i < n; i++) ((void (*)(void *))ls[i].vtable[3])(ls[i].block);
  fsh_listeners_drop(ls, n);
}

// signal.addEventListener("abort", f), or with handler set signal.onabort = f, which replaces the
// handler it had where it stood. On a signal aborted already, f never runs, as in JavaScript.
void fsh_rt_abort_listen(fsh_signal *s, void *block, void **vtable, int32_t handler) {
  pthread_mutex_lock(&s->lock);
  if (s->aborted) {
    pthread_mutex_unlock(&s->lock);
    ((void (*)(void *))vtable[0])(block);
    return;
  }
  fsh_listener mine = { block, vtable, handler };
  for (int64_t i = 0; handler && i < s->nlisteners; i++) {
    if (!s->listeners[i].handler) continue;
    fsh_listener old = s->listeners[i];
    s->listeners[i] = mine;
    pthread_mutex_unlock(&s->lock);
    ((void (*)(void *))old.vtable[0])(old.block);
    return;
  }
  if (s->nlisteners == s->caplisteners) {
    s->caplisteners = s->caplisteners ? s->caplisteners * 2 : 2;
    fsh_listener *grown = fsh_rt_alloc(s->caplisteners * (int64_t)sizeof(fsh_listener));
    if (s->nlisteners) memcpy(grown, s->listeners, s->nlisteners * sizeof(fsh_listener));
    fsh_rt_free(s->listeners);
    s->listeners = grown;
  }
  s->listeners[s->nlisteners++] = mine;
  pthread_mutex_unlock(&s->lock);
}

// A growable stack of signals, so a long chain of 'AbortSignal.any' signals is released or
// aborted in a loop rather than one C frame per link.
typedef struct { fsh_signal **at; int64_t n, cap; } fsh_signal_stack;

static void fsh_signal_push(fsh_signal_stack *st, fsh_signal *s) {
  if (st->n == st->cap) {
    st->cap = st->cap ? st->cap * 2 : 8;
    fsh_signal **grown = fsh_rt_alloc(st->cap * (int64_t)sizeof(fsh_signal *));
    if (st->n) memcpy(grown, st->at, st->n * sizeof(fsh_signal *));
    fsh_rt_free(st->at);
    st->at = grown;
  }
  st->at[st->n++] = s;
}

void fsh_rt_signal_release(fsh_signal *s) {
  if (!s || __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_signal_stack dead = { NULL, 0, 0 };
  for (;;) {
    for (int64_t i = 0; i < s->nsources; i++) {
      fsh_signal *from = s->sources[i];
      pthread_mutex_lock(&from->lock);
      // A place past the list, or holding another, is from a list an abort has since emptied.
      int64_t j = s->places[i];
      if (j >= 0 && j < from->ndeps && from->deps[j].signal == s && from->deps[j].source == i) {
        fsh_dep last = from->deps[--from->ndeps];
        from->deps[j] = last;
        last.signal->places[last.source] = j;
      }
      if (from->ndeps == 0) {
        fsh_rt_free(from->deps);
        from->deps = NULL;
        from->capdeps = 0;
      }
      pthread_mutex_unlock(&from->lock);
      if (__atomic_sub_fetch(&from->count, 1, __ATOMIC_ACQ_REL) == 0) fsh_signal_push(&dead, from);
    }
    fsh_rt_free(s->sources);
    fsh_rt_free(s->places);
    if (s->reason) fsh_rt_str_release(s->reason);
    if (s->listeners) fsh_listeners_drop(s->listeners, s->nlisteners);
    fsh_waiters_free(&s->waiting);
    pthread_mutex_destroy(&s->lock);
    fsh_rt_free(s);
    if (dead.n == 0) break;
    s = dead.at[--dead.n];
  }
  fsh_rt_free(dead.at);
}

int32_t fsh_rt_signal_aborted(fsh_signal *s) {
  return __atomic_load_n(&s->aborted, __ATOMIC_ACQUIRE);
}

// Before a wait given a signal polls: it joins the signal's waiters once, and is told whether
// the signal has aborted.
int32_t fsh_rt_signal_enter(fsh_signal *s, int32_t *waiting, fsh_task *task) {
  pthread_mutex_lock(&s->lock);
  int32_t aborted = s->aborted;
  if (!aborted && !*waiting) {
    fsh_wait_on(&s->waiting, task, waiting);
    *waiting = 1;
  }
  pthread_mutex_unlock(&s->lock);
  return aborted;
}

// Once a wait given a signal is over, it leaves the signal's waiters if it is still there.
void fsh_rt_signal_leave(fsh_signal *s, int32_t *waiting, fsh_task *task) {
  if (!*waiting) return;
  *waiting = 0;
  pthread_mutex_lock(&s->lock);
  fsh_task *mine = fsh_unwait(&s->waiting, task, waiting);
  pthread_mutex_unlock(&s->lock);
  if (mine) fsh_task_release(mine);
}

// 'AbortSignal.timeout(ms)': a signal the timer thread aborts after ms, holding a count on it
// until then.
fsh_signal *fsh_rt_signal_timeout(int64_t ms) {
  fsh_signal *s = fsh_rt_signal_new();
  s->count = 2;
  int64_t now = fsh_now();
  ms = ms > 0 ? ms : 0;
  fsh_timer_add(ms > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + ms * 1000000, NULL, s, NULL);
  return s;
}

// 'AbortSignal.any(signals)': a signal that aborts with the first of its n sources to, or is
// aborted already when one of them is.
fsh_signal *fsh_rt_signal_any(fsh_signal **from, int64_t n) {
  fsh_signal *s = fsh_rt_signal_new();
  if (n > 0) {
    s->sources = fsh_rt_alloc(n * (int64_t)sizeof(fsh_signal *));
    s->places = fsh_rt_alloc(n * (int64_t)sizeof(int64_t));
  }
  for (int64_t i = 0; i < n; i++) {
    fsh_signal *f = from[i];
    __atomic_fetch_add(&f->count, 1, __ATOMIC_RELAXED);
    s->places[i] = -1;
    s->sources[s->nsources++] = f;
    pthread_mutex_lock(&f->lock);
    if (__atomic_load_n(&f->aborted, __ATOMIC_ACQUIRE)) {
      if (!__atomic_load_n(&s->aborted, __ATOMIC_ACQUIRE) && f->reason) {
        fsh_rt_str_retain(f->reason);
        s->reason = f->reason;
      }
      __atomic_store_n(&s->aborted, 1, __ATOMIC_RELEASE);
    }
    else if (!__atomic_load_n(&s->aborted, __ATOMIC_ACQUIRE)) {
      if (f->ndeps == f->capdeps) {
        f->capdeps = f->capdeps ? f->capdeps * 2 : 4;
        fsh_dep *grown = fsh_rt_alloc(f->capdeps * (int64_t)sizeof(fsh_dep));
        if (f->ndeps) memcpy(grown, f->deps, f->ndeps * sizeof(fsh_dep));
        fsh_rt_free(f->deps);
        f->deps = grown;
      }
      s->places[i] = f->ndeps;
      f->deps[f->ndeps++] = (fsh_dep){ s, i };
    }
    pthread_mutex_unlock(&f->lock);
  }
  return s;
}

// Aborts once, waking every task waiting on the signal to see it, then its dependents the same
// way. Each signal on the stack holds a count of the loop's own; a dependent whose count already
// reached zero is being freed, so it is passed over, not revived.
// abort(reason): the first abort's reason is kept, NULL giving the default; a dependent takes its
// source's.
void fsh_rt_signal_abort_with(fsh_signal *s, fsh_str *reason) {
  __atomic_fetch_add(&s->count, 1, __ATOMIC_RELAXED);
  pthread_mutex_lock(&s->lock);
  if (!s->aborted && !s->reason && reason) {
    fsh_rt_str_retain(reason);
    s->reason = reason;
  }
  pthread_mutex_unlock(&s->lock);
  fsh_signal_stack todo = { NULL, 0, 0 };
  fsh_signal_push(&todo, s);
  while (todo.n > 0) {
    s = todo.at[--todo.n];
    pthread_mutex_lock(&s->lock);
    int32_t first = !s->aborted;
    __atomic_store_n(&s->aborted, 1, __ATOMIC_RELEASE);
    fsh_waiter *waiting = fsh_waiters_take(&s->waiting);
    fsh_listener *listeners = first ? s->listeners : NULL;
    int64_t nlisteners = first ? s->nlisteners : 0;
    if (first) {
      s->listeners = NULL;
      s->nlisteners = s->caplisteners = 0;
    }
    for (int64_t i = 0; i < s->ndeps; i++) {
      fsh_signal *d = s->deps[i].signal;
      int64_t c = __atomic_load_n(&d->count, __ATOMIC_ACQUIRE);
      while (c > 0 && !__atomic_compare_exchange_n(&d->count, &c, c + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {}
      if (c <= 0) continue;
      pthread_mutex_lock(&d->lock);
      if (!d->aborted && !d->reason && s->reason) {
        fsh_rt_str_retain(s->reason);
        d->reason = s->reason;
      }
      pthread_mutex_unlock(&d->lock);
      fsh_signal_push(&todo, d);
    }
    fsh_rt_free(s->deps);
    s->deps = NULL;
    s->ndeps = s->capdeps = 0;
    pthread_mutex_unlock(&s->lock);
    fsh_waiters_wake(waiting, 1);
    // Run with no lock held, so a listener may read the signal or abort another.
    if (listeners) fsh_listeners_run(listeners, nlisteners);
    fsh_rt_signal_release(s);
  }
  fsh_rt_free(todo.at);
}

void fsh_rt_signal_abort(fsh_signal *s) {
  fsh_rt_signal_abort_with(s, NULL);
}

// signal.reason: NULL until it aborts, then its reason, or JavaScript's default wording.
fsh_str *fsh_rt_signal_reason(fsh_signal *s) {
  pthread_mutex_lock(&s->lock);
  fsh_str *reason = s->aborted ? s->reason : NULL;
  int aborted = s->aborted;
  if (reason) fsh_rt_str_retain(reason);
  pthread_mutex_unlock(&s->lock);
  if (!aborted || reason) return reason;
  return fsh_rt_str_from_cstring("This operation was aborted");
}

// AbortSignal.abort(reason): a signal aborted already.
fsh_signal *fsh_rt_signal_aborted_new(fsh_str *reason) {
  fsh_signal *s = fsh_rt_signal_new();
  fsh_rt_signal_abort_with(s, reason);
  return s;
}

// A task group's block, shared by the 'taskGroup' call awaiting it, the handle its closure spawns
// through, and every task spawned into it: its count, its lock, how many of its tasks aren't
// done, the task awaiting them, its signal, the first error a task threw, kept as the type the
// await throws until the awaiter takes it, the first panic's reason, and whether the await is
// over, after which dropping the awaiter's handle aborts nothing. With a limit, at most max of
// its tasks run at once: a spawn past it waits in queue, in order, counted live but not running.
//
// Lock order: a group's lock is the innermost there is. Nothing else is locked and nothing is
// called while it is held: fsh_run gives its task's list's lock back before a task's end takes it, and
// the signal is aborted, the awaiter woken and every count released only once it is given back.
typedef struct fsh_group {
  int64_t count; pthread_mutex_t lock; int64_t live; fsh_task *waiter; fsh_signal *signal;
  int32_t errored, over; fsh_str *panic; void *error; int64_t error_size; fsh_drop_fn drop_error;
  int64_t max, running, first, queued, room; fsh_task **queue;
} fsh_group;

// A new group with one count, its closure's, running at most max tasks at once, or any number at 0.
fsh_group *fsh_rt_group_new(int64_t max) {
  fsh_group *g = fsh_rt_alloc(sizeof(fsh_group));
  g->count = 1;
  g->max = max;
  g->running = g->first = g->queued = g->room = 0;
  g->queue = NULL;
  pthread_mutex_init(&g->lock, NULL);
  g->live = 0;
  g->waiter = NULL;
  g->signal = fsh_rt_signal_new();
  g->errored = g->over = 0;
  g->panic = NULL;
  g->error = NULL;
  g->error_size = 0;
  g->drop_error = NULL;
  return g;
}

// The awaiter's count on a group just made, before anything runs: with it, room for an error of
// the type the await throws, when it throws one, and the function dropping one never taken.
void fsh_rt_group_scope(fsh_group *g, int64_t error_size, fsh_drop_fn drop_error) {
  __atomic_fetch_add(&g->count, 1, __ATOMIC_RELAXED);
  if (error_size < 0) return;
  g->error = fsh_rt_alloc(error_size > 0 ? error_size : 1);
  g->error_size = error_size;
  g->drop_error = drop_error;
}

// Another handle to the group's signal.
fsh_signal *fsh_rt_group_signal(fsh_group *g) {
  __atomic_fetch_add(&g->signal->count, 1, __ATOMIC_RELAXED);
  return g->signal;
}

// The group's closure threw: its tasks are told to stop.
void fsh_rt_group_abort(fsh_group *g) {
  fsh_rt_signal_abort(g->signal);
}

void fsh_rt_group_release(fsh_group *g) {
  if (!g || __atomic_sub_fetch(&g->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (g->errored && g->drop_error) g->drop_error(g->error);
  fsh_rt_free(g->error);
  fsh_rt_str_release(g->panic);
  if (g->waiter) fsh_task_release(g->waiter);
  fsh_rt_signal_release(g->signal);
  fsh_rt_free(g->queue);
  pthread_mutex_destroy(&g->lock);
  fsh_rt_free(g);
}

// Drops the awaiter's handle. Before the await is over, its future was dropped where it waited:
// the group's signal is aborted, and its tasks finish on their own, waking nobody.
void fsh_rt_group_drop(fsh_group *g) {
  if (!g) return;
  pthread_mutex_lock(&g->lock);
  int32_t over = g->over;
  fsh_task *waiter = g->waiter;
  g->waiter = NULL;
  pthread_mutex_unlock(&g->lock);
  if (waiter) fsh_task_release(waiter);
  if (!over) fsh_rt_signal_abort(g->signal);
  fsh_rt_group_release(g);
}

// Starts a future as a task of the group, which waits for it and gives no handle to it: the
// runtime's reference is the task's only one, and the task holds a count on the group.
void fsh_rt_group_spawn(fsh_group *g, fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void (*fail)(void *, void *), void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 0);
  t->refs = 1;
  __atomic_fetch_add(&g->count, 1, __ATOMIC_RELAXED);
  t->group = g;
  t->fail = fail;
  int32_t start = 1;
  pthread_mutex_lock(&g->lock);
  g->live++;
  if (g->max > 0 && g->running >= g->max) {
    start = 0;
    if (g->first + g->queued == g->room) {
      if (g->first > 0) {
        memmove(g->queue, g->queue + g->first, g->queued * sizeof(fsh_task *));
        g->first = 0;
      }
      if (g->queued == g->room) {
        g->room = g->room ? g->room * 2 : 8;
        fsh_task **grown = fsh_rt_alloc(g->room * sizeof(fsh_task *));
        if (g->queued) memcpy(grown, g->queue, g->queued * sizeof(fsh_task *));
        fsh_rt_free(g->queue);
        g->queue = grown;
      }
    }
    g->queue[g->first + g->queued++] = t;
  } else {
    g->running++;
  }
  pthread_mutex_unlock(&g->lock);
  if (start) fsh_schedule(t);
}

// A task of a group is done. The first to throw gives the group its error and the first to
// panic its reason, and either aborts the group's signal; then the task is no longer live, and
// the last one wakes the awaiter. The error is moved outside the lock: only the task that
// claimed the group's room for it writes there, and it is read once no task is live.
static void fsh_group_done(fsh_group *g, fsh_task *t, int32_t result) {
  if (result >= 2) {
    fsh_str *reason = result == 3 ? t->panic : NULL;
    int32_t claimed = 0;
    fsh_rt_str_retain(reason);
    pthread_mutex_lock(&g->lock);
    if (result == 2 && t->fail && g->error && !g->errored) g->errored = claimed = 1;
    if (reason && !g->panic) {
      g->panic = reason;
      reason = NULL;
    }
    pthread_mutex_unlock(&g->lock);
    fsh_rt_str_release(reason);
    if (claimed) {
      t->fail(fsh_output(t), g->error);
      t->outcome = 0;
    }
    fsh_rt_signal_abort(g->signal);
  }
  fsh_task *next = NULL;
  pthread_mutex_lock(&g->lock);
  if (g->queued > 0) {
    next = g->queue[g->first++];
    if (--g->queued == 0) g->first = 0;
  } else {
    g->running--;
  }
  fsh_task *waiter = --g->live == 0 ? g->waiter : NULL;
  if (waiter) g->waiter = NULL;
  pthread_mutex_unlock(&g->lock);
  if (next) fsh_schedule(next);
  fsh_wake_waiter(waiter);
}

// Awaits a group's tasks. While any is live, the awaiting task is noted for the last of them to
// wake, and this gives 0; so it does while the group's closure is still running and no task has
// failed. Once none is live, it gives 1, or 2 with the first error a task threw moved to out; if
// a task panicked, the awaiter panics at at instead, as one awaiting that task would.
int32_t fsh_rt_group_wait(fsh_group *g, fsh_task *waiter, void *out, const char *at, int32_t running) {
  fsh_task *old = NULL;
  fsh_str *panic = NULL;
  int32_t result = 0;
  pthread_mutex_lock(&g->lock);
  if (g->live > 0) {
    if (g->waiter != waiter) {
      old = g->waiter;
      __atomic_fetch_add(&waiter->refs, 1, __ATOMIC_RELAXED);
      g->waiter = waiter;
    }
  } else if (!running || g->errored || g->panic) {
    g->over = 1;
    panic = g->panic;
    g->panic = NULL;
    result = 1;
    if (!panic && g->errored) {
      memcpy(out, g->error, g->error_size);
      g->errored = 0;
      result = 2;
    }
  }
  pthread_mutex_unlock(&g->lock);
  if (old) fsh_task_release(old);
  if (panic) {
    char reason[1100];
    fsh_str *text = panic;
    FSH_OPEN(text);
    int n = snprintf(reason, sizeof reason, "a task this awaited panicked: %.*s", (int)text->length, text->bytes);
    fsh_rt_str_release(panic);
    fsh_panic_at(at);
    fputs(reason, stderr);
    fsh_panic_reason(reason, n < (int)sizeof reason ? (size_t)n : sizeof reason - 1);
    fsh_rt_panic("\ncatch what can fail inside the group's tasks, or 'spawn' one and await 'handle.join()' to catch its panic\n");
  }
  if (result == 0 && !running) fsh_task_wait(waiter, "task_group", 0);
  return result;
}

// A group's future is cancelled where it waits: the group no longer wakes its task.
void fsh_rt_group_leave(fsh_group *g) {
  if (!g) return;
  pthread_mutex_lock(&g->lock);
  fsh_task *waiter = g->waiter;
  g->waiter = NULL;
  pthread_mutex_unlock(&g->lock);
  if (waiter) fsh_task_release(waiter);
}

// 'process.shutdown': a signal the first SIGINT or SIGTERM aborts. Its handlers are installed the
// first time a program asks for it, so one that never does dies at Ctrl-C as usual. A handler
// only writes the signal's number to a nonblocking pipe, as async-signal-safe code must; a thread
// of its own reads it, aborting the signal the first time and exiting with 128 plus the number the
// second, flushing output but running no drops. The block is static and the runtime holds a count
// on it, so it is never freed.
static fsh_signal fsh_shutdown;
static pthread_once_t fsh_shutdown_once = PTHREAD_ONCE_INIT;
static int fsh_shutdown_pipe[2];

static void fsh_shutdown_caught(int sig) {
  int saved = errno;
  unsigned char number = (unsigned char)sig;
  (void)!write(fsh_shutdown_pipe[1], &number, 1);
  errno = saved;
}

// The second signal's exit flushes what output it can. A stream another thread holds, as one
// blocked writing a line to a full pipe does, is skipped; a flush that blocks itself is cut off
// by the watcher's exit a second later.
static int32_t fsh_shutdown_code;

static void *fsh_shutdown_flush(void *arg) {
  FILE *streams[2] = { stdout, stderr };
  for (int i = 0; i < 2; i++) {
    if (ftrylockfile(streams[i]) != 0) continue;
    fflush(streams[i]);
    funlockfile(streams[i]);
  }
  _exit(fsh_shutdown_code);
}

static void *fsh_shutdown_watch(void *arg) {
  int32_t seen = 0;
  for (;;) {
    unsigned char number;
    ssize_t got = read(fsh_shutdown_pipe[0], &number, 1);
    if (got < 0 && errno == EINTR) continue;
    if (got <= 0) return NULL;
    if (seen++ == 0) {
      __atomic_store_n(&fsh_shutdown_busy, 1, __ATOMIC_SEQ_CST);
      if (!__atomic_load_n(&fsh_stopping, __ATOMIC_SEQ_CST)) fsh_rt_signal_abort(&fsh_shutdown);
      __atomic_store_n(&fsh_shutdown_busy, 0, __ATOMIC_SEQ_CST);
      if (__atomic_load_n(&fsh_stopping, __ATOMIC_SEQ_CST)) {
        pthread_mutex_lock(&fsh_park);
        pthread_cond_signal(&fsh_left);
        pthread_mutex_unlock(&fsh_park);
      }
      continue;
    }
    fsh_shutdown_code = 128 + number;
    pthread_t flusher;
    if (pthread_create(&flusher, NULL, fsh_shutdown_flush, NULL) == 0) {
      struct timespec bound = { 1, 0 };
      nanosleep(&bound, NULL);
    }
    _exit(fsh_shutdown_code);
  }
}

static void fsh_shutdown_waiters_free(void) {
  pthread_mutex_lock(&fsh_shutdown.lock);
  fsh_waiters w = fsh_shutdown.waiting;
  fsh_shutdown.waiting = FSH_NO_WAITERS;
  pthread_mutex_unlock(&fsh_shutdown.lock);
  fsh_waiters_free(&w);
}

static void fsh_shutdown_start(void) {
  fsh_sim_init();
  fsh_shutdown.count = 1;
  pthread_mutex_init(&fsh_shutdown.lock, NULL);
  fsh_shutdown_end = fsh_shutdown_waiters_free;
  // In deterministic simulation mode, never spawn a background signal-watcher thread that would
  // race on fsh_sim_ready; leave default SIGINT/SIGTERM process termination in place.
  if (fsh_sim_active) return;
  const char *failed = "fish: the shutdown signal couldn't be set up, so SIGINT and SIGTERM end the program at once\n";
  if (pipe(fsh_shutdown_pipe) != 0) return (void)fputs(failed, stderr);
  fcntl(fsh_shutdown_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_shutdown_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_shutdown_pipe[1], F_SETFL, O_NONBLOCK);
  pthread_t watcher;
  if (pthread_create(&watcher, NULL, fsh_shutdown_watch, NULL) != 0) return (void)fputs(failed, stderr);
  pthread_detach(watcher);
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_handler = fsh_shutdown_caught;
  sigemptyset(&caught.sa_mask);
  caught.sa_flags = SA_RESTART;
  sigaction(SIGINT, &caught, NULL);
  sigaction(SIGTERM, &caught, NULL);
}

// serve's per-request budgets, each an i64 handle to std. Limits are 0 for none, CPU in ms.
int64_t fsh_rt_budget_new(int64_t max_bytes, int64_t max_tasks, int64_t max_cpu_ms) {
  fsh_budget *b = fsh_rt_alloc(sizeof(fsh_budget));
  memset(b, 0, sizeof *b);
  b->refs = 1;
  b->max_bytes = max_bytes;
  // The handler's own task counts, so the limit is on the tasks it spawns besides.
  b->max_tasks = max_tasks > 0 ? max_tasks + 1 : 0;
  b->max_cpu_ns = max_cpu_ms * 1000000;
  b->signal = fsh_rt_signal_new();
  return (int64_t)(intptr_t)b;
}

// Makes the budget the one this thread's spawns and allocations count against, 0 none, until
// left: std enters one only around spawning a request's handler.
void fsh_rt_budget_enter(int64_t b) {
  fsh_budget_now = (fsh_budget *)(intptr_t)b;
}

// Which limit went over first: 0 none, 1 bytes, 2 tasks, 3 CPU.
int64_t fsh_rt_budget_over(int64_t b) {
  return __atomic_load_n(&((fsh_budget *)(intptr_t)b)->over, __ATOMIC_ACQUIRE);
}

void fsh_rt_budget_release(int64_t b) {
  fsh_budget_release((fsh_budget *)(intptr_t)b);
}

// The signal the budget aborts when a limit goes over, as a counted handle.
fsh_signal *fsh_rt_budget_signal(int64_t b) {
  fsh_signal *s = ((fsh_budget *)(intptr_t)b)->signal;
  __atomic_fetch_add(&s->count, 1, __ATOMIC_RELAXED);
  return s;
}

fsh_signal *fsh_rt_signal_shutdown(void) {
  pthread_once(&fsh_shutdown_once, fsh_shutdown_start);
  __atomic_fetch_add(&fsh_shutdown.count, 1, __ATOMIC_RELAXED);
  return &fsh_shutdown;
}

// Signals a program listens for, counted as they arrive. A handler only writes the signal's number
// to a nonblocking pipe, as async-signal-safe code must, and a thread of its own counts them, so
// std can see a new delivery by its count going up. A signal listened for this way replaces
// whatever handled it before, the shutdown signal's SIGINT and SIGTERM handlers included.
static int64_t fsh_signal_counts[65];
static int fsh_signals_pipe[2] = { -1, -1 };
static pthread_once_t fsh_signals_once = PTHREAD_ONCE_INIT;
static int32_t fsh_signals_ready = 0;

static void fsh_signals_caught(int sig) {
  int saved = errno;
  unsigned char number = (unsigned char)sig;
  (void)!write(fsh_signals_pipe[1], &number, 1);
  errno = saved;
}

static void *fsh_signals_watch(void *arg) {
  for (;;) {
    unsigned char number;
    ssize_t got = read(fsh_signals_pipe[0], &number, 1);
    if (got < 0 && errno == EINTR) continue;
    if (got <= 0) return NULL;
    if (number < 65) __atomic_fetch_add(&fsh_signal_counts[number], 1, __ATOMIC_RELEASE);
  }
}

static void fsh_signals_start(void) {
  if (pipe(fsh_signals_pipe) != 0) return;
  fcntl(fsh_signals_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_signals_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_signals_pipe[1], F_SETFL, O_NONBLOCK);
  pthread_t watcher;
  if (pthread_create(&watcher, NULL, fsh_signals_watch, NULL) != 0) return;
  pthread_detach(watcher);
  fsh_signals_ready = 1;
}

// Starts counting signal n, giving how many have arrived so far, or -1 when it can't be caught.
int64_t fsh_rt_signal_listen(int64_t n) {
  if (n < 1 || n > 64 || n == SIGKILL || n == SIGSTOP) return -1;
#ifdef FSH_PROFILE
  if (n == SIGPROF && fsh_prof_is_active()) return -1;
#endif
  pthread_once(&fsh_signals_once, fsh_signals_start);
  if (!fsh_signals_ready) return -1;
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_handler = fsh_signals_caught;
  sigemptyset(&caught.sa_mask);
  caught.sa_flags = SA_RESTART;
  if (sigaction((int)n, &caught, NULL) != 0) return -1;
  return __atomic_load_n(&fsh_signal_counts[n], __ATOMIC_ACQUIRE);
}

int64_t fsh_rt_signal_count(int64_t n) {
  return n < 1 || n > 64 ? 0 : __atomic_load_n(&fsh_signal_counts[n], __ATOMIC_ACQUIRE);
}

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
typedef struct { int32_t writing; fsh_task *task; } fsh_interest;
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
      fsh_io_directory *grown = calloc(1, sizeof(fsh_io_directory) + (size_t)size * sizeof(fsh_interests *));
      grown->size = size;
      if (dir) memcpy(grown->pages, dir->pages, (size_t)dir->size * sizeof(fsh_interests *));
      __atomic_store_n(&fsh_io_pages, grown, __ATOMIC_RELEASE);
      dir = grown;
    }
    page = dir->pages[index];
    if (!page) {
      page = calloc(FSH_IO_PAGE, sizeof(fsh_interests));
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
  fsh_afd_op *op = calloc(1, sizeof *op);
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
  pthread_mutex_t *lock = fsh_io_lock_of(fd);
  pthread_mutex_lock(lock);
  fsh_interests *in = fsh_io_interests(fd, 1);
  int32_t at = 0;
  while (at < in->count && (in->items[at].writing != writing || in->items[at].task != task)) at++;
  if (at == in->count) {
    if (in->count == in->capacity) {
      in->capacity = in->capacity ? in->capacity * 2 : 2;
      in->items = realloc(in->items, (size_t)in->capacity * sizeof(fsh_interest));
    }
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    in->items[in->count++] = (fsh_interest){ writing, task };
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

// Takes out the interests in a socket that are ready, or all of them when it is closing, and
// wakes their tasks outside the lock. On epoll, what is still wanted of it is armed again.
static void fsh_io_take(int fd, int32_t readable, int32_t writable, int32_t closing) {
  pthread_mutex_t *lock = fsh_io_lock_of(fd);
  pthread_mutex_lock(lock);
  fsh_interests *in = fsh_io_interests(fd, 0);
  fsh_task **woken = NULL;
  int64_t count = 0;
  for (int32_t i = 0; in && i < in->count;) {
    fsh_interest *it = &in->items[i];
    if (!(closing || (it->writing ? writable : readable))) { i++; continue; }
    woken = realloc(woken, (count + 1) * sizeof *woken);
    woken[count++] = it->task;
    in->items[i] = in->items[--in->count];
  }
#if !defined(__APPLE__) && !defined(_WIN32)
  if (!closing && in && in->count > 0) fsh_io_arm(fd, in->items[0].writing);
#endif
  pthread_mutex_unlock(lock);
  for (int64_t i = 0; i < count; i++) fsh_wake_waiter(woken[i]);
  free(woken);
}

// A socket is closing: those waiting on it are woken, to find it gone.
static void fsh_io_forget(int fd) { fsh_io_take(fd, 0, 0, 1); }

// Wakes the tasks waiting on what the kernel says is ready.
static void fsh_io_ready(int fd, int32_t readable, int32_t writable) { fsh_io_take(fd, readable, writable, 0); }

static void *fsh_io_loop(void *arg) {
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
      for (int32_t i = 0; i < left.count; i++) fsh_task_release(left.items[i].task);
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
// A stream's read and write timeouts are in nanoseconds, 0 for none, and each deadline the time a
// read or write waiting now gives up, 0 when none waits.
typedef struct { int64_t count; int fd; int32_t tried; int64_t deadline; struct fsh_file_job *lookup; void *tls; const struct fsh_tls_ops *tls_ops; struct fsh_sim_sock *sim; int64_t read_timeout, write_timeout, read_deadline, write_deadline; } fsh_socket;
typedef struct fsh_tls_ops {
  int32_t (*read)(fsh_socket *s, int64_t max, fsh_task *task, fsh_array *out, fsh_str **message);
  int32_t (*write)(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, fsh_str **message);
  // Gives a listener's new connection its TLS state, or 0 when it can't.
  int (*accepted)(fsh_socket *listener, fsh_socket *conn);
  void (*release)(fsh_socket *s);
  // Sends close_notify ahead of the write half's FIN, when it can without waiting.
  void (*shutdown)(fsh_socket *s);
} fsh_tls_ops;

// Linux marks a new socket close-on-exec as it makes it, so a child spawned on another thread
// meanwhile can't inherit it; macOS can't, and its spawns close what they don't name instead.
#ifdef __APPLE__
#define FSH_SOCK_CLOEXEC 0
#define FSH_ACCEPT(fd) accept(fd, NULL, NULL)
#else
#define FSH_SOCK_CLOEXEC SOCK_CLOEXEC
#define FSH_ACCEPT(fd) accept4(fd, NULL, NULL, SOCK_CLOEXEC)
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
  s->read_timeout = s->write_timeout = s->read_deadline = s->write_deadline = 0;
  return s;
}

void fsh_rt_socket_release(fsh_socket *s) {
  if (!s || __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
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
  int found = access(c, F_OK) == 0;
  fsh_rt_free(c);
  return found;
}

// statSync and lstatSync: size, mode, kind (1 a file, 2 a directory, 3 a symbolic link, 0
// anything else) and the modification time in milliseconds, as Stats has them.
int32_t fsh_rt_fs_stat(fsh_str *path, int32_t follow, int64_t *out, double *mtime, fsh_str **error) {
  const char *syscall = follow ? "stat" : "lstat";
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, syscall, "");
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

// mkdtempSync: a new directory named by the prefix and six random characters.
int32_t fsh_rt_fs_mkdtemp(fsh_str *prefix, fsh_str **out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(prefix);
  if (!c) return fsh_fs_failed(error, EINVAL, "mkdtemp", "");
  size_t n = strlen(c);
  char *pattern = fsh_rt_alloc(n + 7);
  memcpy(pattern, c, n);
  memcpy(pattern + n, "XXXXXX", 7);
  fsh_rt_free(c);
  char *made = fsh_rt_alloc(n + 7);
  memcpy(made, pattern, n + 7);
  int32_t result = 1;
  if (mkdtemp(made)) *out = fsh_rt_str_from_cstring(made);
  else result = fsh_fs_failed(error, errno, "mkdtemp", pattern);
  fsh_rt_free(made);
  fsh_rt_free(pattern);
  return result;
}

// mkdirSync. With recursive, a walk up: a prefix missing its parent is retried after
// the prefix cut at its last '/', so *out is the first directory made as that prefix spells it,
// or NULL when every one existed. A failure names the path as given.
int32_t fsh_rt_fs_mkdir(fsh_str *path, int32_t recursive, int64_t mode, fsh_str **out, fsh_str **error) {
  *out = NULL;
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "mkdir", "");
  size_t n = strlen(c), room = 16;
  // Each pending prefix by its length; a parent removed while the walk runs can make more.
  size_t *pending = fsh_rt_alloc(room * sizeof(size_t)), count = 0;
  pending[count++] = n;
  char *at = fsh_rt_alloc(n + 1);
  int failure = 0;
  while (count > 0 && !failure) {
    size_t length = pending[--count];
    memcpy(at, c, length);
    at[length] = 0;
    int made = mkdir(at, (mode_t)mode) == 0 ? 0 : errno;
    char *slash = strrchr(at, '/');
    if (!recursive) failure = made;
    else if (made == 0) {
      if (!*out) *out = fsh_rt_str_from_cstring(at);
    } else if (made == EACCES || made == ENOSPC || made == ENOTDIR || made == EPERM) failure = made;
    else if (made == ENOENT && slash) {
      if (count + 2 > room) {
        size_t *grown = fsh_rt_alloc(room * 2 * sizeof(size_t));
        memcpy(grown, pending, count * sizeof(size_t));
        fsh_rt_free(pending);
        pending = grown;
        room *= 2;
      }
      pending[count++] = length;
      pending[count++] = (size_t)(slash - at);
    } else if (made != ENOENT || count == 0) {
      struct stat st;
      if (stat(at, &st) != 0) failure = errno;
      else if (!S_ISDIR(st.st_mode)) failure = made == EEXIST && count > 0 ? ENOTDIR : EEXIST;
    }
  }
  int32_t result = failure ? fsh_fs_failed(error, failure, "mkdir", c) : 1;
  if (failure && *out) {
    fsh_rt_str_release(*out);
    *out = NULL;
  }
  fsh_rt_free(at);
  fsh_rt_free(pending);
  fsh_rt_free(c);
  return result;
}

// A two-path call's failure, worded as "ENOENT: no such file or directory, rename 'a' -> 'b'",
// its path the first.
static int32_t fsh_fs_failed_two(fsh_str **error, int number, const char *syscall, const char *from, const char *to) {
  char code[32], text[200];
  fsh_errno_words(number, code, sizeof code, text, sizeof text);
  size_t size = strlen(code) + strlen(text) + strlen(syscall) + strlen(from) + strlen(to) + 24;
  char *message = fsh_rt_alloc(size);
  snprintf(message, size, "%s: %s, %s '%s' -> '%s'", code, text, syscall, from, to);
  int32_t failed = fsh_io_parts(error, message, code, syscall, from);
  fsh_rt_free(message);
  return failed;
}

// renameSync.
int32_t fsh_rt_fs_rename(fsh_str *from, fsh_str *to, fsh_str **error) {
  char *a = fsh_rt_str_cstring(from), *b = fsh_rt_str_cstring(to);
  int32_t result = !a || !b ? fsh_fs_failed_two(error, EINVAL, "rename", a ? a : "", b ? b : "")
    : rename(a, b) != 0 ? fsh_fs_failed_two(error, errno, "rename", a, b) : 1;
  fsh_rt_free(a);
  fsh_rt_free(b);
  return result;
}

// The copy itself, as libuv makes it on every system: 0 or an errno. The source opened (a link
// followed), the destination opened or made with its mode (through a link, even a dangling one),
// a copy onto the same file left alone, the times and mode carried over, then the source's size
// in bytes; a failed copy's destination is removed.
static int fsh_copy_file(const char *from, const char *to, int64_t mode) {
  int in = open(from, O_RDONLY | O_CLOEXEC);
  if (in < 0) return errno;
  struct stat src, dst;
  if (fstat(in, &src) != 0) {
    int failure = errno;
    close(in);
    return failure;
  }
  int out = open(to, O_WRONLY | O_CREAT | O_CLOEXEC | (mode & 1 ? O_EXCL : 0), src.st_mode);
  if (out < 0) {
    int failure = errno;
    close(in);
    return failure;
  }
  int failure = 0;
  if (!(mode & 1)) {
    if (fstat(out, &dst) != 0) failure = errno;
    else if (src.st_dev == dst.st_dev && src.st_ino == dst.st_ino) {
      close(in);
      close(out);
      return 0;
    } else if (ftruncate(out, 0) != 0) failure = errno;
  }
#ifdef __APPLE__
  struct timespec times[2] = { src.st_atimespec, src.st_mtimespec };
#else
  struct timespec times[2] = { src.st_atim, src.st_mtim };
#endif
  if (!failure) {
    (void)futimens(out, times);
    (void)!fchown(out, src.st_uid, src.st_gid);
    if (fchmod(out, src.st_mode) != 0 && errno != EPERM) failure = errno;
  }
  int done = 0;
#ifdef __APPLE__
  if (!failure && (mode & 4)) failure = ENOSYS;
  // Darwin's sendfile, which libuv tries first, refuses a directory this way.
  if (!failure && S_ISDIR(src.st_mode)) failure = ENOTSUP;
#else
  if (!failure && (mode & 6)) {
    // FICLONE, written out as linux/fs.h defines it.
    done = ioctl(out, 0x40049409, in) == 0;
    if (!done && (mode & 4)) failure = errno;
  }
#endif
  char buffer[65536];
  int positioned = 1;
  for (off_t at = 0; !failure && !done && at < src.st_size;) {
    size_t want = src.st_size - at < (off_t)sizeof buffer ? (size_t)(src.st_size - at) : sizeof buffer;
    ssize_t got = positioned ? pread(in, buffer, want, at) : read(in, buffer, want);
    if (got < 0 && errno == EINTR) continue;
    if (got < 0 && positioned && at == 0 && (errno == EIO || errno == ESPIPE)) {
      positioned = 0;
      continue;
    }
    if (got <= 0) {
      if (got < 0) failure = errno;
      break;
    }
    for (ssize_t put = 0; put < got && !failure;) {
      ssize_t n = write(out, buffer + put, got - put);
      if (n >= 0) put += n;
      else if (errno != EINTR) failure = errno;
    }
    at += got;
  }
  close(in);
  // An interrupted close has still closed the descriptor, as libuv counts it.
  if (close(out) != 0 && errno != EINTR && !failure) failure = errno;
  if (failure) unlink(to);
  return failure;
}

// copyFileSync, its mode the bits of COPYFILE_EXCL (1), COPYFILE_FICLONE (2) and
// COPYFILE_FICLONE_FORCE (4), checked before the copy.
int32_t fsh_rt_fs_copyfile(fsh_str *from, fsh_str *to, int64_t mode, fsh_str **error) {
  if (mode < 0 || mode > 7) return fsh_io_parts(error, "mode is out of range: >= 0 && <= 7", "ERR_OUT_OF_RANGE", "", NULL);
  char *a = fsh_rt_str_cstring(from), *b = fsh_rt_str_cstring(to);
  int failure = !a || !b ? EINVAL : fsh_copy_file(a, b, mode);
  int32_t result = failure ? fsh_fs_failed_two(error, failure, "copyfile", a ? a : "", b ? b : "") : 1;
  fsh_rt_free(a);
  fsh_rt_free(b);
  return result;
}

// unlinkSync.
int32_t fsh_rt_fs_unlink(fsh_str *path, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "unlink", "");
  int32_t result = unlink(c) == 0 ? 1 : fsh_fs_failed(error, errno, "unlink", c);
  fsh_rt_free(c);
  return result;
}

// An errno's Node code and wording, for std's fd calls to make an IoError from: written into
// code and text as C strings.
void fsh_rt_errno_words(int64_t number, char *code, int64_t code_size, char *text, int64_t text_size) {
  fsh_errno_words((int)number, code, (size_t)code_size, text, (size_t)text_size);
}

// The errno a C call the program declared left, kept as the call returns: before the program's
// next step, whose prints and releases run C of their own, can change it.
static _Thread_local int fsh_last_errno = 0;

void fsh_rt_errno_keep(void) {
  fsh_last_errno = errno;
}

// lastError()'s parts: the kept errno, its code written into code and strerror's words into text.
int64_t fsh_rt_last_error(char *code, int64_t code_size, char *text, int64_t text_size) {
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  int number = fsh_last_errno;
  char words[200];
  fsh_errno_words(number, code, (size_t)code_size, words, sizeof words);
  pthread_mutex_lock(&lock);
  snprintf(text, (size_t)text_size, "%s", strerror(number));
  pthread_mutex_unlock(&lock);
  return number;
}

// The string flags for open, as libuv's table reads them, in this system's bits; -1 for one
// it doesn't know.
int64_t fsh_rt_fd_flags(const char *s) {
  size_t length = strlen(s);
  static const struct { const char *names; int64_t bits; } table[] = {
    {"r", O_RDONLY}, {"rs sr", O_RDONLY | O_SYNC}, {"r+", O_RDWR}, {"rs+ sr+", O_RDWR | O_SYNC},
    {"w", O_TRUNC | O_CREAT | O_WRONLY}, {"wx xw", O_TRUNC | O_CREAT | O_WRONLY | O_EXCL},
    {"w+", O_TRUNC | O_CREAT | O_RDWR}, {"wx+ xw+", O_TRUNC | O_CREAT | O_RDWR | O_EXCL},
    {"a", O_APPEND | O_CREAT | O_WRONLY}, {"ax xa", O_APPEND | O_CREAT | O_WRONLY | O_EXCL},
    {"as sa", O_APPEND | O_CREAT | O_WRONLY | O_SYNC}, {"a+", O_APPEND | O_CREAT | O_RDWR},
    {"ax+ xa+", O_APPEND | O_CREAT | O_RDWR | O_EXCL}, {"as+ sa+", O_APPEND | O_CREAT | O_RDWR | O_SYNC},
  };
  for (size_t i = 0; i < sizeof table / sizeof table[0]; i++) {
    for (const char *at = table[i].names; *at;) {
      size_t n = strcspn(at, " ");
      if (n == length && memcmp(at, s, n) == 0) return table[i].bits;
      at += n + (at[n] == ' ');
    }
  }
  return -1;
}

// openSync: the new descriptor, or -errno.
int64_t fsh_rt_fd_open(const char *path, int64_t flags, int64_t mode) {
  int fd;
  do fd = open(path, (int)flags | O_CLOEXEC, (int)mode);
  while (fd < 0 && errno == EINTR);
  return fd < 0 ? -errno : fd;
}

// readSync and writeSync: the count moved, or -errno; a position below 0 is the file's own.
int64_t fsh_rt_fd_read(int64_t fd, uint8_t *at, int64_t length, int64_t position) {
  ssize_t n;
  do n = position < 0 ? read((int)fd, at, (size_t)length) : pread((int)fd, at, (size_t)length, (off_t)position);
  while (n < 0 && errno == EINTR);
  return n < 0 ? -errno : n;
}

int64_t fsh_rt_fd_write(int64_t fd, const uint8_t *at, int64_t length, int64_t position) {
  ssize_t n;
  do n = position < 0 ? write((int)fd, at, (size_t)length) : pwrite((int)fd, at, (size_t)length, (off_t)position);
  while (n < 0 && errno == EINTR);
  return n < 0 ? -errno : n;
}

static double fsh_stat_ms(struct timespec t) {
  return (double)t.tv_sec * 1000 + (double)t.tv_nsec / 1e6;
}

// What Stats holds: size, mode, kind (1 a file, 2 a directory, 3 a link, 0 anything else), nlink,
// dev, ino, uid and gid in out, and the modification, access, change and birth times in
// milliseconds in times. Linux's stat has no birth time, so it is 0 there, as on any
// file system without one.
static void fsh_stat_fill(const struct stat *st, int64_t *out, double *times) {
  out[0] = st->st_size;
  out[1] = st->st_mode;
  out[2] = S_ISREG(st->st_mode) ? 1 : S_ISDIR(st->st_mode) ? 2 : S_ISLNK(st->st_mode) ? 3 : 0;
  out[3] = (int64_t)st->st_nlink;
  out[4] = (int64_t)st->st_dev;
  out[5] = (int64_t)st->st_ino;
  out[6] = st->st_uid;
  out[7] = st->st_gid;
#ifdef __APPLE__
  times[0] = fsh_stat_ms(st->st_mtimespec);
  times[1] = fsh_stat_ms(st->st_atimespec);
  times[2] = fsh_stat_ms(st->st_ctimespec);
  times[3] = fsh_stat_ms(st->st_birthtimespec);
#else
  times[0] = fsh_stat_ms(st->st_mtim);
  times[1] = fsh_stat_ms(st->st_atim);
  times[2] = fsh_stat_ms(st->st_ctim);
  times[3] = 0;
#endif
}

// fstatSync: 0 with what Stats holds, or -errno.
int64_t fsh_rt_fd_stat(int64_t fd, int64_t *out, double *times) {
  struct stat st;
  if (fstat((int)fd, &st) != 0) return -errno;
  fsh_stat_fill(&st, out, times);
  return 0;
}

// statSync and lstatSync: 0 with what Stats holds, or -errno.
int64_t fsh_rt_path_stat(const char *path, int64_t follow, int64_t *out, double *times) {
  struct stat st;
  if ((follow ? stat(path, &st) : lstat(path, &st)) != 0) return -errno;
  fsh_stat_fill(&st, out, times);
  return 0;
}

// fs.constants' open flags, by their place in the list std's constants reads them in.
int64_t fsh_rt_fd_open_flag(int64_t which) {
  static const int64_t flags[] = {O_RDONLY, O_WRONLY, O_RDWR, O_CREAT, O_EXCL, O_TRUNC, O_APPEND, O_NOFOLLOW, O_SYNC};
  return which >= 0 && which < (int64_t)(sizeof flags / sizeof flags[0]) ? flags[which] : 0;
}

// ftruncateSync, fchmodSync, fsyncSync, closeSync and fdatasyncSync on a bare descriptor, by
// which: 0, or -errno. macOS declares no fdatasync, so it syncs the whole file there, as fsyncSync
// does.
// close's EINTR has still closed it, as libuv takes it.
int64_t fsh_rt_fd_call(int64_t which, int64_t fd, int64_t value) {
  int r;
  switch (which) {
    case 0: do r = ftruncate((int)fd, (off_t)value); while (r < 0 && errno == EINTR); break;
    case 1: do r = fchmod((int)fd, (mode_t)value); while (r < 0 && errno == EINTR); break;
    case 2: r = fsync((int)fd); break;
#ifdef __APPLE__
    case 4: r = fsync((int)fd); break;
#else
    case 4: r = fdatasync((int)fd); break;
#endif
    default: r = close((int)fd); if (r < 0 && errno == EINTR) r = 0; break;
  }
  return r < 0 ? -errno : 0;
}

// std:mmap: a whole file mapped read-only and shared. Shared rather than private, because a file
// another process truncates then faults a read past its new end with SIGBUS on every platform,
// where a private mapping on macOS keeps handing back pages it had read ahead. Each live mapping's
// range is in fsh_maps, so the fault handler turns a fault inside one into a panic; a fault
// anywhere else gets the action that was there before, and repeats as it would have.
#if defined(_WIN32) || defined(__wasi__)
int64_t fsh_rt_mmap_map(int64_t fd, int64_t length) { return -ENOSYS; }
void fsh_rt_mmap_unmap(int64_t at, int64_t length) {}
#else
#include <sys/mman.h>
#define FSH_MAPS 256
static uintptr_t fsh_maps[FSH_MAPS][2];
static struct sigaction fsh_maps_bus, fsh_maps_segv;
static pthread_once_t fsh_maps_once = PTHREAD_ONCE_INIT;

// Runs on the faulting thread in a signal frame, which a panic's unwind can't cross, so it does
// what a panic leaves visible and exits.
static void fsh_maps_fault(int sig, siginfo_t *info, void *context) {
  uintptr_t at = (uintptr_t)info->si_addr;
  for (int i = 0; i < FSH_MAPS; i++) {
    uintptr_t start = __atomic_load_n(&fsh_maps[i][0], __ATOMIC_ACQUIRE);
    if (start == 0 || at < start || at >= __atomic_load_n(&fsh_maps[i][1], __ATOMIC_ACQUIRE)) continue;
    fflush(stdout);
    const char message[] = "panicked at a memory-mapped file:\na mapped file was truncated while a view of it was still in use\n";
    ssize_t written = write(2, message, sizeof message - 1);
    (void)written;
    _exit(101);
  }
  sigaction(sig, sig == SIGBUS ? &fsh_maps_bus : &fsh_maps_segv, NULL);
}

static void fsh_maps_start(void) {
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_sigaction = fsh_maps_fault;
  sigemptyset(&caught.sa_mask);
  // On the alternate stack, so a stack overflow still reaches the overflow report it hands on to.
  caught.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigaction(SIGBUS, &caught, &fsh_maps_bus);
  sigaction(SIGSEGV, &caught, &fsh_maps_segv);
}

// The mapping's address, or -errno. A mapping past the table's room still works; a truncation
// under it crashes with SIGBUS rather than panicking.
int64_t fsh_rt_mmap_map(int64_t fd, int64_t length) {
  pthread_once(&fsh_maps_once, fsh_maps_start);
  void *at = mmap(NULL, (size_t)length, PROT_READ, MAP_SHARED, (int)fd, 0);
  if (at == MAP_FAILED) return -errno;
  for (int i = 0; i < FSH_MAPS; i++) {
    uintptr_t free_slot = 0;
    if (__atomic_load_n(&fsh_maps[i][0], __ATOMIC_ACQUIRE) != 0) continue;
    if (!__atomic_compare_exchange_n(&fsh_maps[i][0], &free_slot, (uintptr_t)at, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) continue;
    __atomic_store_n(&fsh_maps[i][1], (uintptr_t)at + (uintptr_t)length, __ATOMIC_RELEASE);
    break;
  }
  return (int64_t)(uintptr_t)at;
}

void fsh_rt_mmap_unmap(int64_t at, int64_t length) {
  for (int i = 0; i < FSH_MAPS; i++) {
    if (__atomic_load_n(&fsh_maps[i][0], __ATOMIC_ACQUIRE) != (uintptr_t)at) continue;
    __atomic_store_n(&fsh_maps[i][1], 0, __ATOMIC_RELEASE);
    __atomic_store_n(&fsh_maps[i][0], 0, __ATOMIC_RELEASE);
    break;
  }
  munmap((void *)(uintptr_t)at, (size_t)length);
}
#endif

// A FileHandle's descriptor: counted, and closed when the last count goes unless close took it
// first, so a handle dropped without close still closes its file. A call on the blocking pool
// holds the descriptor in flight from just before its system call until just after, so a close
// from another task can't free the number for reuse under it: the close then falls to the last
// call to finish.
typedef struct fsh_fd { int64_t count; int64_t fd; int64_t busy; int32_t closing; pthread_mutex_t lock; } fsh_fd;

fsh_fd *fsh_rt_fd_hold(int64_t fd) {
  fsh_fd *f = fsh_rt_alloc(sizeof *f);
  f->count = 1;
  f->fd = fd;
  f->busy = 0;
  f->closing = 0;
  pthread_mutex_init(&f->lock, NULL);
  return f;
}

// The descriptor, or -1 once close was called. A borrowed block crosses as the place holding it.
int64_t fsh_rt_fd_of(fsh_fd **f) {
  pthread_mutex_lock(&(*f)->lock);
  int64_t fd = (*f)->closing ? -1 : (*f)->fd;
  pthread_mutex_unlock(&(*f)->lock);
  return fd;
}

// A call's start: the descriptor, now in flight, or -1 once close was called.
int64_t fsh_rt_fd_begin(fsh_fd **f) {
  pthread_mutex_lock(&(*f)->lock);
  int64_t fd = (*f)->closing ? -1 : (*f)->fd;
  if (fd >= 0) (*f)->busy++;
  pthread_mutex_unlock(&(*f)->lock);
  return fd;
}

// A call's end; the last one after a close closes the file.
void fsh_rt_fd_end(fsh_fd **f) {
  pthread_mutex_lock(&(*f)->lock);
  int64_t shut = --(*f)->busy == 0 && (*f)->closing ? (*f)->fd : -1;
  if (shut >= 0) (*f)->fd = -1;
  pthread_mutex_unlock(&(*f)->lock);
  if (shut >= 0) fsh_rt_fd_call(3, shut, 0);
}

// close: the descriptor for the caller to close, -2 when calls in flight will close it as they
// finish, or -1 when close was called before.
int64_t fsh_rt_fd_take(fsh_fd **f) {
  pthread_mutex_lock(&(*f)->lock);
  int64_t fd = (*f)->closing ? -1 : (*f)->fd;
  (*f)->closing = 1;
  if (fd >= 0 && (*f)->busy > 0) fd = -2;
  else if (fd >= 0) (*f)->fd = -1;
  pthread_mutex_unlock(&(*f)->lock);
  return fd;
}

void fsh_rt_fd_release(fsh_fd *f) {
  if (!f || __atomic_sub_fetch(&f->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (f->fd >= 0) fsh_rt_fd_call(3, f->fd, 0);
  pthread_mutex_destroy(&f->lock);
  fsh_rt_free(f);
}

// fs/promises watch: a watcher over inotify on Linux and kqueue on macOS. Its wait runs on the
// blocking pool and writes each change as 'c' (change) or 'r' (rename), the name relative to the
// watched directory, and a NUL. The watcher is counted: std holds one count, each wait another,
// so a close from the task whose signal aborted wakes a wait still blocked on another thread and
// the last of the two frees it.
typedef struct { char *rel; int fd; int dir; char **names; ino_t *inos; int64_t count; } fsh_watch_entry;
typedef struct {
  int64_t refs;
  int32_t closed;
  int wake[2];
  int queue;
  int recursive;
  int single;
  char *root;
  char *base;
  fsh_watch_entry *entries;
  int64_t entry_count, entry_room;
  // No entry below this index is free.
  int64_t free_from;
  // On Linux, each watch number's entry index plus one, or 0.
  int64_t *by_wd;
  int64_t wd_room;
  int64_t last;
} fsh_watch;

static char *fsh_watch_join(const char *a, const char *b) {
  size_t n = strlen(a), m = strlen(b);
  char *s = malloc(n + m + 2);
  memcpy(s, a, n);
  size_t at = n;
  if (n && m) s[at++] = '/';
  memcpy(s + at, b, m + 1);
  return s;
}

// One write is often several kernel events, as a truncate and then the bytes, so an event the
// same as the one just before it in a wait's batch is left out.
static int64_t fsh_watch_put(fsh_watch *w, uint8_t *out, int64_t size, int64_t at, char kind, const char *name) {
  int64_t n = (int64_t)strlen(name);
  if (at + n + 2 > size) return at;
  if (w->last >= 0 && at - w->last == n + 2 && out[w->last] == (uint8_t)kind && !memcmp(out + w->last + 1, name, (size_t)n)) return at;
  w->last = at;
  out[at] = (uint8_t)kind;
  memcpy(out + at + 1, name, (size_t)n);
  out[at + n + 1] = 0;
  return at + n + 2;
}

// An entry's watch ends with its descriptor on macOS; on Linux it is a watch number, not a
// descriptor, and ends with the inotify descriptor or the kernel's own IN_IGNORED.
static void fsh_watch_drop(fsh_watch *w, fsh_watch_entry *e) {
#ifdef __APPLE__
  if (e->fd >= 0) close(e->fd);
#else
  if (e->fd >= 0 && e->fd < w->wd_room && w->by_wd[e->fd] == e - w->entries + 1) w->by_wd[e->fd] = 0;
#endif
  if (e - w->entries < w->free_from) w->free_from = e - w->entries;
  free(e->rel);
  for (int64_t j = 0; j < e->count; j++) free(e->names[j]);
  free(e->names);
  free(e->inos);
  memset(e, 0, sizeof *e);
  e->fd = -1;
}

static void fsh_watch_free(fsh_watch *w) {
  for (int64_t i = 0; i < w->entry_count; i++) fsh_watch_drop(w, &w->entries[i]);
  free(w->entries);
  free(w->by_wd);
  if (w->queue >= 0) close(w->queue);
  close(w->wake[0]);
  close(w->wake[1]);
  free(w->root);
  free(w->base);
  free(w);
}

static void fsh_watch_release(fsh_watch *w) {
  if (__atomic_sub_fetch(&w->refs, 1, __ATOMIC_ACQ_REL) == 0) fsh_watch_free(w);
}

static fsh_watch_entry *fsh_watch_slot(fsh_watch *w) {
  for (; w->free_from < w->entry_count; w->free_from++)
    if (w->entries[w->free_from].fd < 0 && !w->entries[w->free_from].rel) return &w->entries[w->free_from++];
  if (w->entry_count == w->entry_room) {
    w->entry_room = w->entry_room ? w->entry_room * 2 : 16;
    w->entries = realloc(w->entries, (size_t)w->entry_room * sizeof *w->entries);
  }
  w->free_from = w->entry_count + 1;
  fsh_watch_entry *e = &w->entries[w->entry_count++];
  memset(e, 0, sizeof *e);
  e->fd = -1;
  return e;
}

static int fsh_watch_is_dir(fsh_watch *w, const char *rel) {
  char *path = fsh_watch_join(w->root, rel);
  struct stat st;
  int dir = lstat(path, &st) == 0 && S_ISDIR(st.st_mode);
  free(path);
  return dir;
}

static void fsh_watch_add(fsh_watch *w, const char *rel, int dir);

#ifdef __APPLE__
// kqueue reports a directory's own writes, not its files', so each file is watched by a
// descriptor of its own, and a directory's names and inodes are kept, sorted by name, to tell
// which entry came, went, or was replaced by a rename over it.
typedef struct { char *name; ino_t ino; } fsh_watch_name;

static int fsh_watch_name_order(const void *a, const void *b) {
  return strcmp(((const fsh_watch_name *)a)->name, ((const fsh_watch_name *)b)->name);
}

static void fsh_watch_scan(fsh_watch *w, const char *rel, char ***names, ino_t **inos, int64_t *count) {
  char *path = fsh_watch_join(w->root, rel);
  DIR *d = opendir(path);
  free(path);
  *names = NULL;
  *inos = NULL;
  *count = 0;
  if (!d) return;
  fsh_watch_name *found = NULL;
  int64_t room = 0;
  struct dirent *de;
  while ((de = readdir(d))) {
    if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
    if (*count == room) {
      room = room ? room * 2 : 16;
      found = realloc(found, (size_t)room * sizeof *found);
    }
    found[*count].name = strdup(de->d_name);
    found[*count].ino = de->d_ino;
    (*count)++;
  }
  closedir(d);
  if (!*count) return;
  qsort(found, (size_t)*count, sizeof *found, fsh_watch_name_order);
  *names = malloc((size_t)*count * sizeof **names);
  *inos = malloc((size_t)*count * sizeof **inos);
  for (int64_t i = 0; i < *count; i++) {
    (*names)[i] = found[i].name;
    (*inos)[i] = found[i].ino;
  }
  free(found);
}

static void fsh_watch_child(fsh_watch *w, const char *rel, const char *name) {
  char *child = fsh_watch_join(rel, name);
  int dir = fsh_watch_is_dir(w, child);
  if (!dir || w->recursive) fsh_watch_add(w, child, dir);
  free(child);
}

static void fsh_watch_add(fsh_watch *w, const char *rel, int dir) {
  char *path = fsh_watch_join(w->root, rel);
  int fd = open(path, O_EVTONLY | O_CLOEXEC);
  free(path);
  if (fd < 0) return;
  fsh_watch_entry *e = fsh_watch_slot(w);
  e->fd = fd;
  e->rel = strdup(rel);
  e->dir = dir;
  int64_t index = e - w->entries;
  struct kevent ev;
  EV_SET(&ev, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR, NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_DELETE | NOTE_RENAME, 0, (void *)(intptr_t)index);
  kevent(w->queue, &ev, 1, NULL, 0, NULL);
  if (!dir) return;
  char **names;
  ino_t *inos;
  int64_t count;
  fsh_watch_scan(w, rel, &names, &inos, &count);
  w->entries[index].names = names;
  w->entries[index].inos = inos;
  w->entries[index].count = count;
  for (int64_t i = 0; i < count; i++) fsh_watch_child(w, rel, names[i]);
}

// Drops an entry and, under a directory, everything watched below it.
static void fsh_watch_forget(fsh_watch *w, const char *rel) {
  size_t n = strlen(rel);
  for (int64_t i = 0; i < w->entry_count; i++) {
    char *r = w->entries[i].rel;
    if (r && (!strcmp(r, rel) || (!strncmp(r, rel, n) && r[n] == '/'))) fsh_watch_drop(w, &w->entries[i]);
  }
}

static int64_t fsh_watch_diff(fsh_watch *w, int64_t index, uint8_t *out, int64_t size, int64_t at) {
  char *rel = strdup(w->entries[index].rel);
  char **names;
  ino_t *inos;
  int64_t count;
  fsh_watch_scan(w, rel, &names, &inos, &count);
  fsh_watch_entry *e = &w->entries[index];
  char **old = e->names;
  ino_t *old_inos = e->inos;
  int64_t old_count = e->count;
  e->names = names;
  e->inos = inos;
  e->count = count;
  // Both snapshots are sorted by name, so one walk pairs each name with its match. What went
  // is told first and what came after, each walk in name order.
  for (int pass = 0; pass < 2; pass++) {
    for (int64_t i = 0, j = 0; i < old_count || j < count;) {
      int order = i == old_count ? 1 : j == count ? -1 : strcmp(old[i], names[j]);
      int same = order == 0 && inos[j] == old_inos[i];
      if (!same && pass == 0 && order <= 0) {
        char *child = fsh_watch_join(rel, old[i]);
        at = fsh_watch_put(w, out, size, at, 'r', child);
        fsh_watch_forget(w, child);
        free(child);
      }
      if (!same && pass == 1 && order >= 0) {
        if (order > 0) {
          char *child = fsh_watch_join(rel, names[j]);
          at = fsh_watch_put(w, out, size, at, 'r', child);
          free(child);
        }
        fsh_watch_child(w, rel, names[j]);
      }
      if (order <= 0) i++;
      if (order >= 0) j++;
    }
  }
  for (int64_t i = 0; i < old_count; i++) free(old[i]);
  free(old);
  free(old_inos);
  free(rel);
  return at;
}

static int fsh_watch_start(fsh_watch *w) {
  w->queue = kqueue();
  if (w->queue < 0) return errno;
  fcntl(w->queue, F_SETFD, FD_CLOEXEC);
  struct kevent ev;
  EV_SET(&ev, w->wake[0], EVFILT_READ, EV_ADD, 0, 0, (void *)(intptr_t)-1);
  kevent(w->queue, &ev, 1, NULL, 0, NULL);
  fsh_watch_add(w, "", !w->single);
  return w->entry_count ? 0 : errno ? errno : ENOENT;
}

// One change's events, or none for a change no one asked about, as a directory's attributes: the
// new end of what's written, -1 when nothing is waiting, -2 once woken or the queue fails.
static int64_t fsh_watch_take(fsh_watch *w, uint8_t *out, int64_t size, int64_t at, int block) {
  struct kevent ev;
  struct timespec zero = { 0, 0 };
  int n;
  do n = kevent(w->queue, NULL, 0, &ev, 1, block ? NULL : &zero);
  while (n < 0 && errno == EINTR);
  if (n < 0) return -2;
  if (n == 0) return -1;
  int64_t index = (int64_t)(intptr_t)ev.udata;
  if (index < 0) return -2;
  fsh_watch_entry *e = &w->entries[index];
  if (e->fd < 0) return at;
  const char *name = w->single ? w->base : e->rel;
  if (e->dir && (ev.fflags & NOTE_WRITE)) return fsh_watch_diff(w, index, out, size, at);
  if (e->dir && !(ev.fflags & (NOTE_DELETE | NOTE_RENAME))) return at;
  // A watched entry's own removal is told by its directory's diff; only the root has no directory.
  if (ev.fflags & (NOTE_DELETE | NOTE_RENAME)) return index == 0 ? fsh_watch_put(w, out, size, at, 'r', w->base) : at;
  return fsh_watch_put(w, out, size, at, 'c', name);
}
#else
#if !defined(__wasi__) && !defined(_WIN32)
#include <sys/inotify.h>
#endif
// inotify watches a directory's files itself; a recursive watch adds each directory below.
static void fsh_watch_add(fsh_watch *w, const char *rel, int dir) {
  char *path = fsh_watch_join(w->root, rel);
  int wd = inotify_add_watch(w->queue, path, IN_MODIFY | IN_ATTRIB | IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_DELETE_SELF | IN_MOVE_SELF | (dir ? IN_ONLYDIR : 0));
  if (wd < 0) {
    free(path);
    return;
  }
  fsh_watch_entry *e = fsh_watch_slot(w);
  e->fd = wd;
  e->rel = strdup(rel);
  e->dir = dir;
  if (wd >= w->wd_room) {
    int64_t room = w->wd_room ? w->wd_room : 16;
    while (room <= wd) room *= 2;
    w->by_wd = realloc(w->by_wd, (size_t)room * sizeof *w->by_wd);
    memset(w->by_wd + w->wd_room, 0, (size_t)(room - w->wd_room) * sizeof *w->by_wd);
    w->wd_room = room;
  }
  // A path whose inode is already watched gets its watch number again; the later entry wins.
  w->by_wd[wd] = e - w->entries + 1;
  if (!dir || !w->recursive) {
    free(path);
    return;
  }
  DIR *d = opendir(path);
  free(path);
  if (!d) return;
  struct dirent *de;
  while ((de = readdir(d))) {
    if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
    char *child = fsh_watch_join(rel, de->d_name);
    if (fsh_watch_is_dir(w, child)) fsh_watch_add(w, child, 1);
    free(child);
  }
  closedir(d);
}

static int fsh_watch_start(fsh_watch *w) {
  w->queue = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
  if (w->queue < 0) return errno;
  errno = 0;
  fsh_watch_add(w, "", !w->single);
  return w->entry_count ? 0 : errno ? errno : ENOENT;
}

static int64_t fsh_watch_take(fsh_watch *w, uint8_t *out, int64_t size, int64_t at, int block) {
  struct pollfd fds[2] = { { w->queue, POLLIN, 0 }, { w->wake[0], POLLIN, 0 } };
  int n;
  do n = poll(fds, 2, block ? -1 : 0);
  while (n < 0 && errno == EINTR);
  if (n < 0) return -2;
  if (n == 0) return -1;
  if (fds[1].revents) return -2;
  // Read only what's sure to fit, so no event is read and then lost for want of room.
  char buffer[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
  if (size - at < (int64_t)sizeof buffer + 64) return -1;
  ssize_t got = read(w->queue, buffer, sizeof buffer);
  if (got <= 0) return at;
  for (char *p = buffer; p < buffer + got;) {
    struct inotify_event *ev = (struct inotify_event *)p;
    p += sizeof *ev + ev->len;
    int64_t index = ev->wd >= 0 && ev->wd < w->wd_room ? w->by_wd[ev->wd] - 1 : -1;
    if (index < 0) continue;
    fsh_watch_entry *e = &w->entries[index];
    if (ev->mask & IN_IGNORED) {
      fsh_watch_drop(w, e);
      continue;
    }
    char kind = ev->mask & (IN_MODIFY | IN_ATTRIB) ? 'c' : 'r';
    if (ev->len == 0) {
      // A directory's own events below the root are told by its parent.
      if (e == &w->entries[0] || w->single) at = fsh_watch_put(w, out, size, at, kind, w->base);
      continue;
    }
    char *child = fsh_watch_join(e->rel, ev->name);
    at = fsh_watch_put(w, out, size, at, kind, child);
    if (w->recursive && (ev->mask & IN_ISDIR) && (ev->mask & (IN_CREATE | IN_MOVED_TO))) fsh_watch_add(w, child, 1);
    free(child);
  }
  return at;
}
#endif

// The watcher for a path, or -errno: ENOENT for a missing one.
int64_t fsh_rt_watch_open(const char *path, int64_t recursive) {
  struct stat st;
  if (stat(path, &st) != 0) return -errno;
  fsh_watch *w = calloc(1, sizeof *w);
  w->refs = 1;
  w->queue = -1;
  w->recursive = (int)recursive;
  w->single = !S_ISDIR(st.st_mode);
  w->root = strdup(path);
  const char *slash = strrchr(path, '/');
  w->base = strdup(slash && slash[1] ? slash + 1 : path);
  if (pipe(w->wake) != 0) {
    int failed = errno;
    free(w->root);
    free(w->base);
    free(w);
    return -failed;
  }
  fcntl(w->wake[0], F_SETFD, FD_CLOEXEC);
  fcntl(w->wake[1], F_SETFD, FD_CLOEXEC);
  int failed = fsh_watch_start(w);
  if (failed) {
    fsh_watch_free(w);
    return -failed;
  }
  return (int64_t)(intptr_t)w;
}

// A count for the wait about to start, taken before it reaches the blocking pool.
void fsh_rt_watch_hold(int64_t handle) {
  __atomic_add_fetch(&((fsh_watch *)(intptr_t)handle)->refs, 1, __ATOMIC_ACQ_REL);
}

// Blocks until there are changes, then writes them and whatever else is already waiting: the
// bytes written, or 0 once the watcher is closed. Gives up the count fsh_rt_watch_hold took.
int64_t fsh_rt_watch_wait(int64_t handle, uint8_t *out, int64_t size) {
  fsh_watch *w = (fsh_watch *)(intptr_t)handle;
  int64_t at = 0;
  w->last = -1;
  while (!__atomic_load_n(&w->closed, __ATOMIC_ACQUIRE)) {
    int64_t next = fsh_watch_take(w, out, size, at, at == 0);
    if (next == -2) break;
    if (next == -1) {
      if (at > 0) break;
      continue;
    }
    at = next;
    if (size - at < 4096) break;
  }
  if (__atomic_load_n(&w->closed, __ATOMIC_ACQUIRE)) at = 0;
  fsh_watch_release(w);
  return at;
}

// Ends the watcher: a wait in flight wakes and gives 0, and the last count frees it.
void fsh_rt_watch_close(int64_t handle) {
  fsh_watch *w = (fsh_watch *)(intptr_t)handle;
  if (__atomic_exchange_n(&w->closed, 1, __ATOMIC_ACQ_REL)) return;
  char byte = 1;
  ssize_t ignored = write(w->wake[1], &byte, 1);
  (void)ignored;
  fsh_watch_release(w);
}

// accessSync, its mode the bits of R_OK, W_OK and X_OK, checked before the call.
int32_t fsh_rt_fs_access(fsh_str *path, int64_t mode, fsh_str **error) {
  if (mode < 0 || mode > 7) return fsh_io_parts(error, "mode is out of range: >= 0 && <= 7", "ERR_OUT_OF_RANGE", "", NULL);
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "access", "");
  int32_t result = access(c, (int)mode) == 0 ? 1 : fsh_fs_failed(error, errno, "access", c);
  fsh_rt_free(c);
  return result;
}

// chmodSync, its mode already checked by std.
int32_t fsh_rt_fs_chmod(fsh_str *path, int64_t mode, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "chmod", "");
  int32_t result = chmod(c, (mode_t)mode) == 0 ? 1 : fsh_fs_failed(error, errno, "chmod", c);
  fsh_rt_free(c);
  return result;
}

// symlinkSync, or with symbolic 0 linkSync: path made a link to target.
int32_t fsh_rt_fs_link(fsh_str *target, fsh_str *path, int32_t symbolic, fsh_str **error) {
  const char *syscall = symbolic ? "symlink" : "link";
  char *a = fsh_rt_str_cstring(target), *b = fsh_rt_str_cstring(path);
  int32_t result = !a || !b ? fsh_fs_failed_two(error, EINVAL, syscall, a ? a : "", b ? b : "")
    : (symbolic ? symlink(a, b) : link(a, b)) != 0 ? fsh_fs_failed_two(error, errno, syscall, a, b) : 1;
  fsh_rt_free(a);
  fsh_rt_free(b);
  return result;
}

// readlinkSync: a link's text, read into a buffer grown until it holds all of it.
int32_t fsh_rt_fs_readlink(fsh_str *path, fsh_str **out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "readlink", "");
  for (size_t room = 256;; room *= 2) {
    char *text = fsh_rt_alloc(room);
    ssize_t n = readlink(c, text, room);
    if (n >= 0 && (size_t)n < room) {
      text[n] = 0;
      *out = fsh_rt_str_from_cstring(text);
      fsh_rt_free(text);
      fsh_rt_free(c);
      return 1;
    }
    int failure = errno;
    fsh_rt_free(text);
    if (n < 0) {
      int32_t failed = fsh_fs_failed(error, failure, "readlink", c);
      fsh_rt_free(c);
      return failed;
    }
  }
}

// fs/promises realpath: libuv's realpath(3), unlike realpathSync's walk, every failure named
// realpath with the path as given.
int32_t fsh_rt_fs_realpath_native(fsh_str *path, fsh_str **out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "realpath", "");
  char *resolved = realpath(c, NULL);
  if (!resolved) {
    int32_t failed = fsh_fs_failed(error, errno, "realpath", c);
    fsh_rt_free(c);
    return failed;
  }
  fsh_rt_free(c);
  *out = fsh_rt_str_from_cstring(resolved);
  free(resolved);
  return 1;
}

// A time in seconds as libuv 1.51 hands it to utimensat, cut to whole microseconds.
static struct timespec fsh_utime_spec(double time) {
  struct timespec ts;
  ts.tv_sec = time;
  ts.tv_nsec = (time - ts.tv_sec) * 1e9;
  ts.tv_nsec -= ts.tv_nsec % 1000;
  if (ts.tv_nsec < 0) {
    ts.tv_nsec += 1e9;
    ts.tv_sec -= 1;
  }
  return ts;
}

// utimesSync, or with follow 0 lutimesSync, its times in seconds; NaN and the infinities are
// refused first, atime before mtime.
int32_t fsh_rt_fs_utimes(fsh_str *path, double atime, double mtime, int32_t follow, fsh_str **error) {
  double times[2] = {atime, mtime};
  for (int i = 0; i < 2; i++) {
    if (isfinite(times[i])) continue;
    char message[160];
    snprintf(message, sizeof message, "The \"time\" argument must be an instance of Date or an Time in seconds. Received type number (%s)", isnan(times[i]) ? "NaN" : times[i] > 0 ? "Infinity" : "-Infinity");
    return fsh_io_parts(error, message, "ERR_INVALID_ARG_TYPE", "", NULL);
  }
  const char *syscall = follow ? "utime" : "lutime";
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, syscall, "");
  struct timespec ts[2] = {fsh_utime_spec(atime), fsh_utime_spec(mtime)};
  int32_t result = utimensat(AT_FDCWD, c, ts, follow ? 0 : AT_SYMLINK_NOFOLLOW) == 0 ? 1 : fsh_fs_failed(error, errno, syscall, c);
  fsh_rt_free(c);
  return result;
}

// An entry another process removed since the walk listed it is gone already, which is no failure.
static int fsh_remove_one(const char *path, const struct stat *st, int kind, struct FTW *walk) {
  (void)st;
  (void)kind;
  (void)walk;
  return remove(path) != 0 && errno != ENOENT;
}

// rmSync: a file, or with recursive a directory and all inside it; force passes over a missing
// path. A directory given without recursive has its own message.
int32_t fsh_rt_fs_rm(fsh_str *path, int32_t recursive, int32_t force, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "lstat", "");
  struct stat st;
  int32_t result = 1;
  if (lstat(c, &st) != 0) {
    if (!(force && errno == ENOENT)) result = fsh_fs_failed(error, errno, "lstat", c);
  } else if (S_ISDIR(st.st_mode) && !recursive) {
    size_t size = strlen(c) + 64;
    char *message = fsh_rt_alloc(size);
    snprintf(message, size, "Path is a directory: rm returned EISDIR (is a directory) %s", c);
    result = fsh_io_parts(error, message, "ERR_FS_EISDIR", "rm", c);
    fsh_rt_free(message);
  } else if ((S_ISDIR(st.st_mode) ? nftw(c, fsh_remove_one, 16, FTW_DEPTH | FTW_PHYS) : unlink(c)) != 0) {
    result = fsh_fs_failed(error, errno, "rm", c);
  }
  fsh_rt_free(c);
  return result;
}

// A signal's name, as a child's is given: "SIGTERM", or NULL for one it doesn't name.
const char *fsh_rt_signal_name(int64_t number) {
  static const struct { int number; const char *name; } names[] = {
    { SIGHUP, "SIGHUP" }, { SIGINT, "SIGINT" }, { SIGQUIT, "SIGQUIT" }, { SIGILL, "SIGILL" }, { SIGTRAP, "SIGTRAP" },
    { SIGABRT, "SIGABRT" }, { SIGBUS, "SIGBUS" }, { SIGFPE, "SIGFPE" }, { SIGKILL, "SIGKILL" }, { SIGUSR1, "SIGUSR1" },
    { SIGSEGV, "SIGSEGV" }, { SIGUSR2, "SIGUSR2" }, { SIGPIPE, "SIGPIPE" }, { SIGALRM, "SIGALRM" }, { SIGTERM, "SIGTERM" },
    { SIGCHLD, "SIGCHLD" }, { SIGCONT, "SIGCONT" }, { SIGSTOP, "SIGSTOP" }, { SIGTSTP, "SIGTSTP" }, { SIGTTIN, "SIGTTIN" },
    { SIGTTOU, "SIGTTOU" }, { SIGURG, "SIGURG" }, { SIGXCPU, "SIGXCPU" }, { SIGXFSZ, "SIGXFSZ" }, { SIGVTALRM, "SIGVTALRM" },
    { SIGPROF, "SIGPROF" }, { SIGWINCH, "SIGWINCH" }, { SIGIO, "SIGIO" }, { SIGSYS, "SIGSYS" },
  };
  for (size_t i = 0; i < sizeof names / sizeof names[0]; i++) if (names[i].number == number) return names[i].name;
  return NULL;
}

// os.constants.errno: the error names Node lists, each with this platform's number, in Node's
// order; a name the platform lacks is left out.
static const struct { int number; const char *name; } fsh_errno_names[] = {
#ifdef E2BIG
  { E2BIG, "E2BIG" },
#endif
#ifdef EACCES
  { EACCES, "EACCES" },
#endif
#ifdef EADDRINUSE
  { EADDRINUSE, "EADDRINUSE" },
#endif
#ifdef EADDRNOTAVAIL
  { EADDRNOTAVAIL, "EADDRNOTAVAIL" },
#endif
#ifdef EAFNOSUPPORT
  { EAFNOSUPPORT, "EAFNOSUPPORT" },
#endif
#ifdef EAGAIN
  { EAGAIN, "EAGAIN" },
#endif
#ifdef EALREADY
  { EALREADY, "EALREADY" },
#endif
#ifdef EBADF
  { EBADF, "EBADF" },
#endif
#ifdef EBADMSG
  { EBADMSG, "EBADMSG" },
#endif
#ifdef EBUSY
  { EBUSY, "EBUSY" },
#endif
#ifdef ECANCELED
  { ECANCELED, "ECANCELED" },
#endif
#ifdef ECHILD
  { ECHILD, "ECHILD" },
#endif
#ifdef ECONNABORTED
  { ECONNABORTED, "ECONNABORTED" },
#endif
#ifdef ECONNREFUSED
  { ECONNREFUSED, "ECONNREFUSED" },
#endif
#ifdef ECONNRESET
  { ECONNRESET, "ECONNRESET" },
#endif
#ifdef EDEADLK
  { EDEADLK, "EDEADLK" },
#endif
#ifdef EDESTADDRREQ
  { EDESTADDRREQ, "EDESTADDRREQ" },
#endif
#ifdef EDOM
  { EDOM, "EDOM" },
#endif
#ifdef EDQUOT
  { EDQUOT, "EDQUOT" },
#endif
#ifdef EEXIST
  { EEXIST, "EEXIST" },
#endif
#ifdef EFAULT
  { EFAULT, "EFAULT" },
#endif
#ifdef EFBIG
  { EFBIG, "EFBIG" },
#endif
#ifdef EHOSTUNREACH
  { EHOSTUNREACH, "EHOSTUNREACH" },
#endif
#ifdef EIDRM
  { EIDRM, "EIDRM" },
#endif
#ifdef EILSEQ
  { EILSEQ, "EILSEQ" },
#endif
#ifdef EINPROGRESS
  { EINPROGRESS, "EINPROGRESS" },
#endif
#ifdef EINTR
  { EINTR, "EINTR" },
#endif
#ifdef EINVAL
  { EINVAL, "EINVAL" },
#endif
#ifdef EIO
  { EIO, "EIO" },
#endif
#ifdef EISCONN
  { EISCONN, "EISCONN" },
#endif
#ifdef EISDIR
  { EISDIR, "EISDIR" },
#endif
#ifdef ELOOP
  { ELOOP, "ELOOP" },
#endif
#ifdef EMFILE
  { EMFILE, "EMFILE" },
#endif
#ifdef EMLINK
  { EMLINK, "EMLINK" },
#endif
#ifdef EMSGSIZE
  { EMSGSIZE, "EMSGSIZE" },
#endif
#ifdef EMULTIHOP
  { EMULTIHOP, "EMULTIHOP" },
#endif
#ifdef ENAMETOOLONG
  { ENAMETOOLONG, "ENAMETOOLONG" },
#endif
#ifdef ENETDOWN
  { ENETDOWN, "ENETDOWN" },
#endif
#ifdef ENETRESET
  { ENETRESET, "ENETRESET" },
#endif
#ifdef ENETUNREACH
  { ENETUNREACH, "ENETUNREACH" },
#endif
#ifdef ENFILE
  { ENFILE, "ENFILE" },
#endif
#ifdef ENOBUFS
  { ENOBUFS, "ENOBUFS" },
#endif
#ifdef ENODATA
  { ENODATA, "ENODATA" },
#endif
#ifdef ENODEV
  { ENODEV, "ENODEV" },
#endif
#ifdef ENOENT
  { ENOENT, "ENOENT" },
#endif
#ifdef ENOEXEC
  { ENOEXEC, "ENOEXEC" },
#endif
#ifdef ENOLCK
  { ENOLCK, "ENOLCK" },
#endif
#ifdef ENOLINK
  { ENOLINK, "ENOLINK" },
#endif
#ifdef ENOMEM
  { ENOMEM, "ENOMEM" },
#endif
#ifdef ENOMSG
  { ENOMSG, "ENOMSG" },
#endif
#ifdef ENOPROTOOPT
  { ENOPROTOOPT, "ENOPROTOOPT" },
#endif
#ifdef ENOSPC
  { ENOSPC, "ENOSPC" },
#endif
#ifdef ENOSR
  { ENOSR, "ENOSR" },
#endif
#ifdef ENOSTR
  { ENOSTR, "ENOSTR" },
#endif
#ifdef ENOSYS
  { ENOSYS, "ENOSYS" },
#endif
#ifdef ENOTCONN
  { ENOTCONN, "ENOTCONN" },
#endif
#ifdef ENOTDIR
  { ENOTDIR, "ENOTDIR" },
#endif
#ifdef ENOTEMPTY
  { ENOTEMPTY, "ENOTEMPTY" },
#endif
#ifdef ENOTSOCK
  { ENOTSOCK, "ENOTSOCK" },
#endif
#ifdef ENOTSUP
  { ENOTSUP, "ENOTSUP" },
#endif
#ifdef ENOTTY
  { ENOTTY, "ENOTTY" },
#endif
#ifdef ENXIO
  { ENXIO, "ENXIO" },
#endif
#ifdef EOPNOTSUPP
  { EOPNOTSUPP, "EOPNOTSUPP" },
#endif
#ifdef EOVERFLOW
  { EOVERFLOW, "EOVERFLOW" },
#endif
#ifdef EPERM
  { EPERM, "EPERM" },
#endif
#ifdef EPIPE
  { EPIPE, "EPIPE" },
#endif
#ifdef EPROTO
  { EPROTO, "EPROTO" },
#endif
#ifdef EPROTONOSUPPORT
  { EPROTONOSUPPORT, "EPROTONOSUPPORT" },
#endif
#ifdef EPROTOTYPE
  { EPROTOTYPE, "EPROTOTYPE" },
#endif
#ifdef ERANGE
  { ERANGE, "ERANGE" },
#endif
#ifdef EROFS
  { EROFS, "EROFS" },
#endif
#ifdef ESPIPE
  { ESPIPE, "ESPIPE" },
#endif
#ifdef ESRCH
  { ESRCH, "ESRCH" },
#endif
#ifdef ESTALE
  { ESTALE, "ESTALE" },
#endif
#ifdef ETIME
  { ETIME, "ETIME" },
#endif
#ifdef ETIMEDOUT
  { ETIMEDOUT, "ETIMEDOUT" },
#endif
#ifdef ETXTBSY
  { ETXTBSY, "ETXTBSY" },
#endif
#ifdef EWOULDBLOCK
  { EWOULDBLOCK, "EWOULDBLOCK" },
#endif
#ifdef EXDEV
  { EXDEV, "EXDEV" },
#endif
};

const char *fsh_rt_errno_name(int64_t index) {
  return index >= 0 && (size_t)index < sizeof fsh_errno_names / sizeof fsh_errno_names[0] ? fsh_errno_names[index].name : NULL;
}

int64_t fsh_rt_errno_number(int64_t index) {
  return fsh_errno_names[index].number;
}

// A close-on-exec pipe whose ends are above 2: were this process's stdin, stdout or stderr closed,
// an end landing on 0, 1 or 2 would be dup2'd onto itself, which keeps it close-on-exec.
static int fsh_pipe(int fds[2]) {
#ifdef __APPLE__
  if (pipe(fds) != 0) return -1;
#else
  if (pipe2(fds, O_CLOEXEC) != 0) return -1;
#endif
  for (int i = 0; i < 2; i++) {
    int moved = fcntl(fds[i], F_DUPFD_CLOEXEC, 3);
    if (moved < 0) {
      int failure = errno;
      close(fds[0]);
      close(fds[1]);
      fds[0] = fds[1] = -1;
      errno = failure;
      return -1;
    }
    close(fds[i]);
    fds[i] = moved;
  }
  return 0;
}

// Reads what a pipe has into a byte array, giving 0 at its end.
static ssize_t fsh_drain(int fd, fsh_array *into) {
  fsh_array_room(into, 65536, 1);
  ssize_t n = read(fd, into->data + into->length, into->capacity - into->length);
  if (n > 0) into->length += n;
  return n;
}

// A started child's pipes, the input still to write to its stdin, and its pid.
typedef struct {
  pid_t pid;
  int in, out, err;
  uint8_t *input;
  int64_t length;
} fsh_child;

// Writes input to a child's stdin and reads its stdout and stderr until both close, then waits for
// it: numbers gets its pid, exit status (-1 when a signal ended it) and signal (0 for none). Gives
// 0, or the errno that stopped it. With at_exit, reading also stops once the child itself has
// exited, taking what its pipes already hold: a process it left running in
// the background may hold the pipes open long after. With a timeout in milliseconds, a child still
// running then is sent SIGTERM and read as at_exit reads, and its exit status is given as -2.
static int64_t fsh_child_ms(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static int fsh_child_wait(pid_t pid, int in_fd, int out_fd, int err_fd, const uint8_t *input, int64_t length, int64_t *numbers, fsh_array *out, fsh_array *err, int at_exit, int64_t timeout) {
  int failure = 0;
  int64_t deadline = timeout > 0 ? fsh_child_ms() + timeout : 0;
  int timed_out = 0;
  int in[2] = { -1, in_fd }, outp[2] = { out_fd, -1 }, errp[2] = { err_fd, -1 };
  // A child that exits before reading all its input mustn't end this process with SIGPIPE: the
  // signal is held back on this thread while writing and a pending one taken.
  sigset_t pipe_only, before;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &pipe_only, &before);
  if (in[1] >= 0) fcntl(in[1], F_SETFL, fcntl(in[1], F_GETFL) | O_NONBLOCK);
  int64_t written = 0;
  if (in[1] >= 0 && length == 0) {
    close(in[1]);
    in[1] = -1;
  }
  int status = 0, reaped = 0;
  while (in[1] >= 0 || outp[0] >= 0 || errp[0] >= 0) {
    struct pollfd fds[3] = { { in[1], POLLOUT, 0 }, { outp[0], POLLIN, 0 }, { errp[0], POLLIN, 0 } };
    int wait = at_exit ? 50 : -1;
    if (deadline && !timed_out) {
      int64_t left = deadline - fsh_child_ms();
      if (left <= 0) {
        kill(pid, SIGTERM);
        timed_out = at_exit = 1;
        wait = 50;
      } else if (wait < 0 || left < wait) wait = left > INT_MAX ? INT_MAX : (int)left;
    }
    if (poll(fds, 3, wait) < 0) {
      if (errno == EINTR) continue;
      // Closed, a child blocked writing ends with SIGPIPE rather than waiting forever.
      failure = errno;
      for (int i = 0; i < 3; i++) if (fds[i].fd >= 0) close(fds[i].fd);
      break;
    }
    if (in[1] >= 0 && fds[0].revents) {
      ssize_t n = write(in[1], input + written, length - written);
      if (n > 0) written += n;
      if ((n < 0 && errno != EAGAIN && errno != EINTR) || written == length) {
        close(in[1]);
        in[1] = -1;
      }
    }
    if (outp[0] >= 0 && fds[1].revents) {
      ssize_t n = fsh_drain(outp[0], out);
      if (n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN)) {
        close(outp[0]);
        outp[0] = -1;
      }
    }
    if (errp[0] >= 0 && fds[2].revents) {
      ssize_t n = fsh_drain(errp[0], err);
      if (n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN)) {
        close(errp[0]);
        errp[0] = -1;
      }
    }
    if (at_exit && waitpid(pid, &status, WNOHANG) == pid) {
      reaped = 1;
      int *open_fds[2] = { &outp[0], &errp[0] };
      fsh_array *into[2] = { out, err };
      for (int i = 0; i < 2; i++) {
        if (*open_fds[i] < 0) continue;
        fcntl(*open_fds[i], F_SETFL, fcntl(*open_fds[i], F_GETFL) | O_NONBLOCK);
        while (fsh_drain(*open_fds[i], into[i]) > 0) {}
        close(*open_fds[i]);
        *open_fds[i] = -1;
      }
      if (in[1] >= 0) {
        close(in[1]);
        in[1] = -1;
      }
    }
  }
  sigset_t pending;
  sigpending(&pending);
  if (sigismember(&pending, SIGPIPE)) {
    int taken;
    sigwait(&pipe_only, &taken);
  }
  pthread_sigmask(SIG_SETMASK, &before, NULL);
  // No pipe left to wait on, as when every stream is inherited: the deadline is kept by polling.
  while (!reaped && deadline && !timed_out) {
    pid_t w = waitpid(pid, &status, WNOHANG);
    if (w == pid) reaped = 1;
    else if (w < 0 && errno != EINTR) break;
    else {
      int64_t left = deadline - fsh_child_ms();
      if (left <= 0) {
        kill(pid, SIGTERM);
        timed_out = 1;
      } else poll(NULL, 0, left < 10 ? (int)left : 10);
    }
  }
  int waited = pid;
  if (!reaped) while ((waited = waitpid(pid, &status, 0)) < 0 && errno == EINTR) {}
  // ECHILD, when the program has set SIGCHLD to be ignored: how it ended is lost.
  if (waited < 0) failure = errno;
  numbers[0] = pid;
  numbers[1] = timed_out ? -2 : WIFEXITED(status) ? WEXITSTATUS(status) : -1;
  numbers[2] = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
  return failure;
}

// What a child started with bit 9 left: its stdout and stderr, read until they close, and how it
// ended, as fsh_rt_spawn_sync gives them. Blocks, so std runs it on the blocking pool.
int32_t fsh_rt_spawn_finish(int64_t handle, int64_t *numbers, fsh_array *out, fsh_array *err, fsh_str **error) {
  out->data = err->data = NULL;
  out->length = out->capacity = err->length = err->capacity = 0;
  fsh_child *child = (fsh_child *)(intptr_t)handle;
  int failure = fsh_child_wait(child->pid, child->in, child->out, child->err, child->input, child->length, numbers, out, err, 1, 0);
  fsh_rt_free(child->input);
  fsh_rt_free(child);
  if (!failure) return 1;
  char code[32], text[200];
  fsh_errno_words(failure, code, sizeof code, text, sizeof text);
  char message[256];
  snprintf(message, sizeof message, "%s: %s, waitpid", code, text);
  fsh_io_parts(error, message, code, "waitpid", "");
  return 5;
}

// Bionic has posix_spawn_file_actions_addchdir_np only from API 34 and iOS not at all, so there a
// child given a directory is forked and does what the file actions would, then changes directory
// and execs. A failed exec's errno comes back through a close-on-exec pipe, as posix_spawnp
// reports it. As with posix_spawnp, the command is looked for on this process's PATH, not the
// child's.
#if (defined(__ANDROID__) && __ANDROID_API__ < 34) || defined(__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__)
#define FSH_SPAWN_FORKS_FOR_DIR 1
static int fsh_spawn_in(pid_t *pid, const char *file, const char *dir, int *pipes[3], int64_t flags, char **argv, char **envp) {
  const char *search = getenv("PATH");
  int report[2];
  if (fsh_pipe(report) != 0) return errno;
  pid_t child = fork();
  if (child < 0) {
    int failure = errno;
    close(report[0]);
    close(report[1]);
    return failure;
  }
  if (child == 0) {
    for (int fd = 0; fd < 3; fd++) {
      int mode = (flags >> (2 * fd)) & 3;
      int from = mode == 0 ? pipes[fd][fd == 0 ? 0 : 1] : mode == 1 ? fd : open("/dev/null", (fd == 0 ? O_RDONLY : O_WRONLY) | O_CLOEXEC);
      if (from < 0 || (from == fd ? fcntl(fd, F_SETFD, 0) : dup2(from, fd)) < 0) goto failed;
    }
    if ((flags & 1024) && setpgid(0, 0) != 0) goto failed;
#ifdef __APPLE__
    // What POSIX_SPAWN_CLOEXEC_DEFAULT does on the posix_spawnp path: the runtime marks some
    // descriptors close-on-exec only after making them, so only the three streams reach the child.
    for (int fd = 3, top = getdtablesize(); fd < top; fd++) if (fd != report[1]) close(fd);
#endif
    if (chdir(dir) != 0) goto failed;
#ifdef __APPLE__
    extern char **environ;
    environ = envp;
    execvP(file, search ? search : "/usr/bin:/bin", argv);
#else
    // Bionic's execvpe searches the PATH of environ, still this process's, and runs with envp.
    (void)search;
    execvpe(file, argv, envp);
#endif
  failed:;
    int failure = errno;
    write(report[1], &failure, sizeof failure);
    _exit(127);
  }
  close(report[1]);
  int failure = 0;
  ssize_t got;
  while ((got = read(report[0], &failure, sizeof failure)) < 0 && errno == EINTR) {}
  close(report[0]);
  if (got == sizeof failure) waitpid(child, NULL, 0);
  else failure = 0;
  *pid = child;
  return failure;
}
#endif

// spawnSync: runs a command found on PATH with its arguments, in cwd unless that is empty,
// writing input to its stdin and reading its stdout and stderr until both close, then waiting for
// it. Gives 1 with numbers its pid, exit status (-1 when a signal ended it) and signal (0 for
// none), or 5 with the IoError's parts when it couldn't start. flags holds two
// bits per stream from stdin up, 0 piped, 1 inherited and 2 /dev/null; bit 6 has env, "K=V"
// strings, replace the environment; bit 7 words a failure as Bun does; bit 8 has args begin with
// argv[0]; bit 9 only starts the child, giving its pid and a handle that fsh_rt_spawn_finish takes;
// bit 10 starts it in a process group of its own. The bits from 12 up are a timeout in milliseconds.
int32_t fsh_rt_spawn_sync(fsh_str *command, const fsh_array *args, fsh_str *cwd, const fsh_array *input, int64_t flags, const fsh_array *env, int64_t *numbers, fsh_array *out, fsh_array *err, fsh_str **error) {
  out->data = err->data = NULL;
  out->length = out->capacity = err->length = err->capacity = 0;
  char *file = fsh_rt_str_cstring(command);
  char *dir = fsh_rt_str_units(cwd) > 0 ? fsh_rt_str_cstring(cwd) : NULL;
  // With bit 8, args holds argv[0] too, so a command found on another PATH keeps its name.
  int64_t skip = (flags & 256) && args->length > 0 ? 0 : 1;
  char **argv = fsh_rt_alloc((args->length + skip + 1) * sizeof(char *));
  int bad = !file || (fsh_rt_str_units(cwd) > 0 && !dir);
  argv[0] = file;
  for (int64_t i = 0; i < args->length; i++) {
    argv[i + skip] = fsh_rt_str_cstring(((fsh_str **)args->data)[i]);
    bad |= !argv[i + skip];
  }
  argv[args->length + skip] = NULL;
  extern char **environ;
  char **envp = environ;
  if (flags & 64) {
    envp = fsh_rt_alloc((env->length + 1) * sizeof(char *));
    for (int64_t i = 0; i < env->length; i++) {
      envp[i] = fsh_rt_str_cstring(((fsh_str **)env->data)[i]);
      bad |= !envp[i];
    }
    envp[env->length] = NULL;
  }
  int in[2] = { -1, -1 }, outp[2] = { -1, -1 }, errp[2] = { -1, -1 };
  int *pipes[3] = { in, outp, errp };
  int failure = bad ? EINVAL : 0;
  for (int fd = 0; fd < 3 && !failure; fd++) if (((flags >> (2 * fd)) & 3) == 0 && fsh_pipe(pipes[fd]) != 0) failure = errno;
  pid_t pid = 0;
  // What this process printed comes before what a child writes to a stream they share.
  if (!failure && (flags & 60)) fflush(NULL);
  if (!failure) {
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    for (int fd = 0; fd < 3; fd++) {
      int mode = (flags >> (2 * fd)) & 3;
      // A descriptor dup2'd onto itself loses close-on-exec, so an inherited one survives
      // POSIX_SPAWN_CLOEXEC_DEFAULT.
      if (mode == 0) posix_spawn_file_actions_adddup2(&actions, pipes[fd][fd == 0 ? 0 : 1], fd);
      else if (mode == 1) posix_spawn_file_actions_adddup2(&actions, fd, fd);
      else posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0);
    }
#ifndef FSH_SPAWN_FORKS_FOR_DIR
    if (dir) posix_spawn_file_actions_addchdir_np(&actions, dir);
#endif
    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    short spawn_flags = 0;
#ifdef __APPLE__
    // Only the three pipes reach the child, whatever other threads have open.
    spawn_flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
    if (flags & 1024) {
      spawn_flags |= POSIX_SPAWN_SETPGROUP;
      posix_spawnattr_setpgroup(&attributes, 0);
    }
    posix_spawnattr_setflags(&attributes, spawn_flags);
    // A relative command with a slash is looked for in the child's directory. The system is given
    // its whole path, since macOS can start one from there and still answer ENOENT.
    char whole[PATH_MAX], here[PATH_MAX];
    const char *path = file;
    if (dir && file[0] != '/' && strchr(file, '/')) {
      int n = dir[0] == '/' ? snprintf(whole, sizeof whole, "%s/%s", dir, file) : getcwd(here, sizeof here) ? snprintf(whole, sizeof whole, "%s/%s/%s", here, dir, file) : -1;
      if (n > 0 && (size_t)n < sizeof whole) path = whole;
    }
#ifdef FSH_SPAWN_FORKS_FOR_DIR
    failure = dir ? fsh_spawn_in(&pid, path, dir, pipes, flags, argv, envp) : posix_spawnp(&pid, path, &actions, &attributes, argv, envp);
#else
    failure = posix_spawnp(&pid, path, &actions, &attributes, argv, envp);
#endif
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&actions);
  }
  for (int i = 0; i < 2; i++) {
    if (failure && in[1 - i] >= 0) close(in[1 - i]);
    if (failure && outp[i] >= 0) close(outp[i]);
    if (failure && errp[i] >= 0) close(errp[i]);
  }
  if (!failure) {
    if (in[0] >= 0) close(in[0]);
    if (outp[1] >= 0) close(outp[1]);
    if (errp[1] >= 0) close(errp[1]);
    if (flags & 512) {
      // Started only: the pipes and the input wait in a handle for fsh_rt_spawn_finish.
      fsh_child *child = fsh_rt_alloc(sizeof(fsh_child));
      child->pid = pid;
      child->in = in[1];
      child->out = outp[0];
      child->err = errp[0];
      child->length = input->length;
      child->input = fsh_rt_alloc(input->length > 0 ? input->length : 1);
      if (input->length > 0) memcpy(child->input, input->data, input->length);
      numbers[0] = pid;
      numbers[1] = (int64_t)(intptr_t)child;
      numbers[2] = 0;
    } else failure = fsh_child_wait(pid, in[1], outp[0], errp[0], input->data, input->length, numbers, out, err, 0, flags >> 12);
  }
  if (failure) {
    const char *name = !skip && argv[0] ? argv[0] : file ? file : "";
    char code[32], text[200];
    fsh_errno_words(failure, code, sizeof code, text, sizeof text);
    size_t size = 2 * strlen(name) + strlen(text) + 64;
    char *syscall = fsh_rt_alloc(size), *message = fsh_rt_alloc(size);
    if (flags & 128) {
      snprintf(syscall, size, "posix_spawn");
      snprintf(message, size, "%s: %s, posix_spawn '%s'", code, text, name);
    } else {
      snprintf(syscall, size, "spawnSync %s", name);
      snprintf(message, size, "spawnSync %s %s", name, code);
    }
    fsh_io_parts(error, message, code, syscall, name);
    fsh_rt_free(syscall);
    fsh_rt_free(message);
    fsh_rt_free(out->data);
    fsh_rt_free(err->data);
    out->data = err->data = NULL;
    out->length = out->capacity = err->length = err->capacity = 0;
  }
  for (int64_t i = 0; i < args->length + skip; i++) fsh_rt_free(argv[i]);
  if (!skip) fsh_rt_free(file);
  fsh_rt_free(argv);
  if (envp != environ) {
    for (int64_t i = 0; i < env->length; i++) fsh_rt_free(envp[i]);
    fsh_rt_free(envp);
  }
  fsh_rt_free(dir);
  return failure ? 5 : 1;
}

// A blocking task is polled where a worker would poll it; it is the job's only content.
static void fsh_pool_run(fsh_file_job *job) {
  fsh_task *task = job->task;
  fsh_rt_free(job);
  fsh_run(task);
}

static void *fsh_pool_work(void *arg) {
  (void)arg;
  fsh_stack_guard("blocking");
#ifdef FSH_PROFILE
  int prof_slot = fsh_prof_register();
#endif
  pthread_mutex_lock(&fsh_pool_lock);
  for (;;) {
    while (!fsh_pool_head) {
      struct timespec until;
      clock_gettime(CLOCK_REALTIME, &until);
      until.tv_sec += FSH_POOL_IDLE_SECONDS;
      fsh_pool_idle++;
      int waited = pthread_cond_timedwait(&fsh_pool_ready, &fsh_pool_lock, &until);
      fsh_pool_idle--;
      if (waited == ETIMEDOUT && !fsh_pool_head) {
        fsh_pool_threads--;
        pthread_mutex_unlock(&fsh_pool_lock);
#ifdef FSH_PROFILE
        fsh_prof_unregister(prof_slot);
#endif
        fsh_thread_leave();
        return NULL;
      }
    }
    fsh_file_job *job = fsh_pool_head;
    fsh_pool_head = job->next;
    if (!fsh_pool_head) fsh_pool_tail = NULL;
    fsh_pool_queued--;
    pthread_mutex_unlock(&fsh_pool_lock);
    if (job->op == 3) {
      fsh_pool_run(job);
      pthread_mutex_lock(&fsh_pool_lock);
      continue;
    }
#ifdef FSH_LEAK_SITES
    volatile fsh_frame submitter = { job->site, job->name, NULL };
    __atomic_signal_fence(__ATOMIC_RELEASE);
    __atomic_store_n(&fsh_rt_frames, job->name ? (fsh_frame *)&submitter : NULL, __ATOMIC_RELAXED);
#endif
    if (job->op == 0) fsh_file_read(job);
    else if (job->op == 1) fsh_file_write(job);
    else fsh_host_lookup(job);
#ifdef FSH_LEAK_SITES
    __atomic_store_n(&fsh_rt_frames, NULL, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
#endif
    // Under the pool's lock, so a poll from another task can't hand the job over meanwhile.
    pthread_mutex_lock(&fsh_pool_lock);
    fsh_task *task = job->task;
    __atomic_store_n(&job->done, 1, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&fsh_pool_lock);
    fsh_rt_wake(task);
    fsh_task_release(task);
    fsh_rt_file_job_release(job);
    if (__atomic_sub_fetch(&fsh_pool_busy, 1, __ATOMIC_SEQ_CST) == 0 && __atomic_load_n(&fsh_stopping, __ATOMIC_SEQ_CST)) {
      pthread_mutex_lock(&fsh_park);
      pthread_cond_signal(&fsh_left);
      pthread_mutex_unlock(&fsh_park);
    }
    pthread_mutex_lock(&fsh_pool_lock);
  }
}

// Queues a job with the pool's lock held, starting a thread when more jobs wait than threads are
// free. Threads get the workers' 8 MiB stack, since a blocking task runs a program's own calls.
static void fsh_pool_enqueue(fsh_file_job *job) {
  job->next = NULL;
  if (fsh_pool_tail) fsh_pool_tail->next = job;
  else fsh_pool_head = job;
  fsh_pool_tail = job;
  fsh_pool_queued++;
  if (fsh_pool_queued > fsh_pool_idle && fsh_pool_threads < FSH_POOL_MAX) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8 << 20);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    pthread_t thread;
    if (pthread_create(&thread, &attr, fsh_pool_work, NULL) == 0) fsh_pool_threads++;
    pthread_attr_destroy(&attr);
    // With no thread at all, the job would wait forever.
    if (fsh_pool_threads == 0) {
      fputs("fish: couldn't start a thread for the blocking pool\n", stderr);
      abort();
    }
  }
  pthread_cond_signal(&fsh_pool_ready);
}

static void fsh_pool_submit(fsh_file_job *job) {
  if (fsh_sim_active) {
    if (job->op == 0) fsh_file_read(job);
    else if (job->op == 1) fsh_file_write(job);
    else fsh_host_lookup(job);
    fsh_task *task = job->task;
    __atomic_store_n(&job->done, 1, __ATOMIC_RELEASE);
    fsh_rt_wake(task);
    fsh_task_release(task);
    fsh_rt_file_job_release(job);
    return;
  }
  pthread_mutex_lock(&fsh_pool_lock);
#ifdef FSH_LEAK_SITES
  job->site = fsh_rt_frames ? fsh_rt_frames->site : NULL;
  job->name = fsh_rt_frames ? fsh_rt_frames->name : NULL;
#endif
  __atomic_add_fetch(&fsh_pool_busy, 1, __ATOMIC_SEQ_CST);
  fsh_pool_enqueue(job);
  pthread_mutex_unlock(&fsh_pool_lock);
}

static void fsh_pool_task(fsh_task *t) {
  fsh_file_job *job = fsh_rt_alloc(sizeof(fsh_file_job));
  memset(job, 0, sizeof *job);
  job->op = 3;
  job->task = t;
  pthread_mutex_lock(&fsh_pool_lock);
  fsh_pool_enqueue(job);
  pthread_mutex_unlock(&fsh_pool_lock);
}

// Polls a readFile (op 0) or writeFile (op 1): its first poll hands the job to the pool and waits;
// once the thread is done, 1 with what a read gave in out, or 5 with the IoError's parts.
// A job still running is polled by this task: an async generator paused on it may be polled again
// from another task after its wait was cancelled, and the job wakes whoever polled it last.
static int32_t fsh_job_done(fsh_file_job *job, fsh_task *task) {
  if (__atomic_load_n(&job->done, __ATOMIC_ACQUIRE)) return 1;
  fsh_task *old = NULL;
  pthread_mutex_lock(&fsh_pool_lock);
  int32_t done = job->done;
  if (!done && job->task != task) {
    old = job->task;
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    job->task = task;
  }
  pthread_mutex_unlock(&fsh_pool_lock);
  if (old) fsh_task_release(old);
  return done;
}

int32_t fsh_rt_file_poll(fsh_str *path, fsh_array *bytes, fsh_file_job **job_at, int32_t op, fsh_task *task, fsh_array *out, fsh_str **error) {
  fsh_file_job *job = *job_at;
  if (!job) {
    // A path holding a NUL names no file C can open.
    char *c = fsh_rt_str_cstring(path);
    if (!c) return fsh_fs_failed(error, EINVAL, "open", "");
    job = fsh_rt_alloc(sizeof(fsh_file_job));
    memset(job, 0, sizeof *job);
    job->refs = 2;
    job->op = op;
    job->path = c;
    if (op == 1 && bytes->length > 0) {
      job->data.data = fsh_rt_alloc(bytes->length);
      memcpy(job->data.data, bytes->data, bytes->length);
      job->data.length = job->data.capacity = bytes->length;
    }
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    job->task = task;
    *job_at = job;
    fsh_pool_submit(job);
    fsh_task_wait(task, op == 0 ? "file.read" : "file.write", 0);
    return 0;
  }
  if (!fsh_job_done(job, task)) {
    fsh_task_wait(task, op == 0 ? "file.read" : "file.write", 0);
    return 0;
  }
  if (job->error) return fsh_fs_failed(error, job->error, job->syscall, strcmp(job->syscall, "open") == 0 ? job->path : NULL);
  if (op == 0) {
    *out = job->data;
    job->data.data = NULL;
    job->data.length = job->data.capacity = 0;
  }
  return 1;
}

#define FSH_ADDRESS_SIZE(at) ((socklen_t)((at)->ss_family == AF_INET6 ? sizeof(struct sockaddr_in6) : sizeof(struct sockaddr_in)))

static void fsh_address_port(struct sockaddr_storage *at, int64_t port) {
  if (at->ss_family == AF_INET6) ((struct sockaddr_in6 *)at)->sin6_port = htons((uint16_t)port);
  else ((struct sockaddr_in *)at)->sin_port = htons((uint16_t)port);
}

// An IPv4 or IPv6 address and port from a string and a number, or 0 with the message saying why not.
static int fsh_address(fsh_str *host, int64_t port, struct sockaddr_storage *at, fsh_str **message) {
  char *text = fsh_rt_str_cstring(host);
  memset(at, 0, sizeof *at);
  struct sockaddr_in *v4 = (struct sockaddr_in *)at;
  struct sockaddr_in6 *v6 = (struct sockaddr_in6 *)at;
  char reason[320];
  reason[0] = 0;
  if (port < 0 || port > 65535) snprintf(reason, sizeof reason, "port %lld is outside 0 to 65535", (long long)port);
  else if (text && inet_pton(AF_INET, text, &v4->sin_addr) == 1) at->ss_family = AF_INET;
  else if (text && inet_pton(AF_INET6, text, &v6->sin6_addr) == 1) at->ss_family = AF_INET6;
  else snprintf(reason, sizeof reason, "'%.200s' is not an IP address like 127.0.0.1 or ::1; host names aren't looked up", text ? text : "");
  if (!reason[0]) fsh_address_port(at, port);
  fsh_rt_free(text);
  if (reason[0] && message) fsh_io_parts(message, reason, "EINVAL", "connect", NULL);
  return !reason[0];
}

// In-memory virtual TCP network and fault injection for deterministic simulation mode.
// Active only when FISH_SIM_SEED is set; zero impact on real sockets.
enum {
  FSH_SIM_EV_ACCEPT = 1,
  FSH_SIM_EV_CONN_FAIL = 2,
  FSH_SIM_EV_DATA = 3,
  FSH_SIM_EV_EOF = 4,
  FSH_SIM_EV_RESET = 5,
};

typedef struct fsh_sim_sock {
  int64_t refs;
  int32_t kind; // 0 listener, 1 stream
  int32_t closed;
  int32_t peer_eof;
  int32_t peer_reset;
  // Whether the stream's write half was shut down, after which writing fails as on a real socket.
  int32_t wr_shut;
  int32_t connect_state; // 0 connected, 1 connecting, 2 failed
  int connect_errno;
  char host[64];
  uint16_t port;
  char peer_host[64];
  uint16_t peer_port;
  int64_t last_deliver_at;
  struct fsh_sim_sock *peer;
  fsh_waiters waiters;
  // Listener pending accepted connections.
  fsh_socket **accept_q;
  int64_t accept_head, accept_count, accept_cap;
  // Stream receive buffer.
  uint8_t *rx;
  int64_t rx_head, rx_len, rx_cap;
} fsh_sim_sock;

typedef struct {
  int64_t deliver_at;
  uint64_t seq;
  int32_t kind;
  int err;
  fsh_sim_sock *dst;
  fsh_socket *conn;
  uint8_t *data;
  int64_t len;
} fsh_sim_event;

typedef struct {
  char a[96];
  char b[96];
} fsh_sim_partition_rule;

static fsh_sim_sock **fsh_sim_listeners = NULL;
static int64_t fsh_sim_listener_count = 0, fsh_sim_listener_cap = 0;
static fsh_sim_event *fsh_sim_events = NULL;
static int64_t fsh_sim_event_count = 0, fsh_sim_event_cap = 0;
static fsh_sim_partition_rule *fsh_sim_partitions = NULL;
static int64_t fsh_sim_partition_count = 0, fsh_sim_partition_cap = 0;
static int64_t fsh_sim_delay_min_ms = 0, fsh_sim_delay_max_ms = 0;
static double fsh_sim_drop_rate = 0.0;
static uint16_t fsh_sim_next_port = 10000;
static int32_t fsh_sim_stopping = 0;

static void fsh_sim_sock_retain(fsh_sim_sock *s) {
  if (s) s->refs++;
}

static void fsh_sim_sock_release(fsh_sim_sock *s) {
  if (!s || --s->refs > 0) return;
  fsh_waiters_free(&s->waiters);
  free(s->accept_q);
  free(s->rx);
  fsh_rt_free(s);
}

static void fsh_sim_wake_all(fsh_waiters *w) {
  fsh_waiters_wake(fsh_waiters_take(w), !fsh_sim_stopping);
}

static int fsh_sim_event_before(fsh_sim_event a, fsh_sim_event b) {
  return a.deliver_at < b.deliver_at || (a.deliver_at == b.deliver_at && a.seq < b.seq);
}

static void fsh_sim_event_swap(int64_t a, int64_t b) {
  fsh_sim_event t = fsh_sim_events[a];
  fsh_sim_events[a] = fsh_sim_events[b];
  fsh_sim_events[b] = t;
}

static void fsh_sim_event_push(fsh_sim_event ev) {
  if (fsh_sim_event_count == fsh_sim_event_cap) {
    int64_t cap = fsh_sim_event_cap ? fsh_sim_event_cap * 2 : 64;
    fsh_sim_events = realloc(fsh_sim_events, (size_t)cap * sizeof(fsh_sim_event));
    fsh_sim_event_cap = cap;
  }
  ev.seq = ++fsh_timer_seq;
  int64_t at = fsh_sim_event_count++;
  fsh_sim_events[at] = ev;
  while (at > 0 && fsh_sim_event_before(fsh_sim_events[at], fsh_sim_events[(at - 1) / 2])) {
    fsh_sim_event_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
}

static fsh_sim_event fsh_sim_event_pop(void) {
  fsh_sim_event taken = fsh_sim_events[0];
  fsh_sim_events[0] = fsh_sim_events[--fsh_sim_event_count];
  for (int64_t at = 0;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_sim_event_count && fsh_sim_event_before(fsh_sim_events[left], fsh_sim_events[least])) least = left;
    if (right < fsh_sim_event_count && fsh_sim_event_before(fsh_sim_events[right], fsh_sim_events[least])) least = right;
    if (least == at) break;
    fsh_sim_event_swap(at, least);
    at = least;
  }
  return taken;
}

static int64_t fsh_sim_sample_delay_ns(void) {
  if (fsh_sim_delay_max_ms <= 0) return 0;
  uint64_t span = (uint64_t)(fsh_sim_delay_max_ms - fsh_sim_delay_min_ms);
  int64_t ms = fsh_sim_delay_min_ms;
  if (span > 0) {
    uint64_t range = span + 1ULL;
    uint64_t off = range == 0 ? fsh_sim_next_u64(fsh_sim_sched_rng) : (fsh_sim_next_u64(fsh_sim_sched_rng) % range);
    if (off > (uint64_t)(INT64_MAX - ms)) ms = INT64_MAX;
    else ms += (int64_t)off;
  }
  if (ms > (INT64_MAX - fsh_sim_now_ns) / 1000000) return INT64_MAX - fsh_sim_now_ns;
  return ms * 1000000LL;
}

static int64_t fsh_sim_next_deliver_at(fsh_sim_sock *sender) {
  int64_t d = fsh_sim_sample_delay_ns();
  int64_t at = fsh_sim_now_ns + d;
  if (sender && at < sender->last_deliver_at) at = sender->last_deliver_at;
  if (sender) sender->last_deliver_at = at;
  return at;
}

static int fsh_sim_should_drop(void) {
  if (fsh_sim_drop_rate <= 0.0) return 0;
  if (fsh_sim_drop_rate >= 1.0) return 1;
  return fsh_sim_next_f64(fsh_sim_sched_rng) < fsh_sim_drop_rate;
}

static int fsh_sim_endpoint_match(const char *rule, const char *host, uint16_t port) {
  if (strcmp(rule, "*") == 0) return 1;
  if (strcmp(rule, host) == 0) return 1;
  char full[96];
  snprintf(full, sizeof full, "%s:%u", host, (unsigned)port);
  if (strcmp(rule, full) == 0) return 1;
  if (strchr(host, ':') != NULL) {
    snprintf(full, sizeof full, "[%s]:%u", host, (unsigned)port);
    if (strcmp(rule, full) == 0) return 1;
  }
  return 0;
}

static int fsh_sim_is_partitioned(const char *h1, uint16_t p1, const char *h2, uint16_t p2) {
  for (int64_t i = 0; i < fsh_sim_partition_count; i++) {
    const char *a = fsh_sim_partitions[i].a;
    const char *b = fsh_sim_partitions[i].b;
    if ((fsh_sim_endpoint_match(a, h1, p1) && fsh_sim_endpoint_match(b, h2, p2)) ||
        (fsh_sim_endpoint_match(a, h2, p2) && fsh_sim_endpoint_match(b, h1, p1))) {
      return 1;
    }
  }
  return 0;
}

static int fsh_sim_host_matches(const char *listener_host, const char *target_host) {
  if (strcmp(listener_host, target_host) == 0) return 1;
  if (strcmp(listener_host, "::") == 0) return 1;
  if (strcmp(listener_host, "0.0.0.0") == 0 && strchr(target_host, ':') == NULL) return 1;
  return 0;
}

static int fsh_sim_port_in_use(const char *host, uint16_t port) {
  for (int64_t i = 0; i < fsh_sim_listener_count; i++) {
    fsh_sim_sock *l = fsh_sim_listeners[i];
    if (!l->closed && l->port == port && (fsh_sim_host_matches(l->host, host) || fsh_sim_host_matches(host, l->host))) return 1;
  }
  return 0;
}

static uint16_t fsh_sim_alloc_port(const char *host) {
  for (int tries = 0; tries < 50000; tries++) {
    uint16_t p = fsh_sim_next_port++;
    if (fsh_sim_next_port > 60000) fsh_sim_next_port = 10000;
    if (!fsh_sim_port_in_use(host, p)) return p;
  }
  return 0;
}

static fsh_socket *fsh_sim_socket_new(int32_t kind, const char *host, uint16_t port) {
  fsh_sim_sock *sim = fsh_rt_alloc(sizeof(fsh_sim_sock));
  memset(sim, 0, sizeof *sim);
  sim->refs = 1;
  sim->kind = kind;
  snprintf(sim->host, sizeof sim->host, "%s", host);
  sim->port = port;
  fsh_socket *s = fsh_rt_alloc(sizeof(fsh_socket));
  memset(s, 0, sizeof *s);
  s->count = 1;
  s->fd = -1;
  s->sim = sim;
  return s;
}

static void fsh_sim_listener_add(fsh_sim_sock *l) {
  if (fsh_sim_listener_count == fsh_sim_listener_cap) {
    int64_t cap = fsh_sim_listener_cap ? fsh_sim_listener_cap * 2 : 16;
    fsh_sim_listeners = realloc(fsh_sim_listeners, (size_t)cap * sizeof(fsh_sim_sock *));
    fsh_sim_listener_cap = cap;
  }
  fsh_sim_listeners[fsh_sim_listener_count++] = l;
}

static void fsh_sim_listener_remove(fsh_sim_sock *l) {
  for (int64_t i = 0; i < fsh_sim_listener_count; i++) {
    if (fsh_sim_listeners[i] == l) {
      fsh_sim_listeners[i] = fsh_sim_listeners[--fsh_sim_listener_count];
      return;
    }
  }
}

static fsh_sim_sock *fsh_sim_listener_find(const char *host, uint16_t port) {
  for (int64_t i = 0; i < fsh_sim_listener_count; i++) {
    fsh_sim_sock *l = fsh_sim_listeners[i];
    if (!l->closed && l->port == port && fsh_sim_host_matches(l->host, host)) return l;
  }
  return NULL;
}

static void fsh_sim_sock_close(fsh_sim_sock *s) {
  s->closed = 1;
  if (s->kind == 0) {
    fsh_sim_listener_remove(s);
    while (s->accept_count > 0) {
      fsh_socket *conn = s->accept_q[s->accept_head];
      s->accept_head = (s->accept_head + 1) % s->accept_cap;
      s->accept_count--;
      fsh_rt_socket_release(conn);
    }
    fsh_sim_wake_all(&s->waiters);
  } else {
    fsh_sim_wake_all(&s->waiters);
    fsh_sim_sock *peer = s->peer;
    s->peer = NULL;
    if (peer) {
      if (!peer->closed && !fsh_sim_stopping) {
        int64_t at = fsh_sim_next_deliver_at(s);
        fsh_sim_sock_retain(peer);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_EOF, 0, peer, NULL, NULL, 0 });
      }
      fsh_sim_sock_release(peer);
    }
  }
  fsh_sim_sock_release(s);
}

static void fsh_sim_deliver_event(fsh_sim_event ev) {
  if (ev.kind == FSH_SIM_EV_ACCEPT) {
    fsh_sim_sock *l = ev.dst;
    fsh_socket *srv_sock = ev.conn;
    fsh_sim_sock *srv = srv_sock->sim;
    fsh_sim_sock *cli = srv->peer;
    int part = cli ? (fsh_sim_is_partitioned(cli->host, cli->port, l->host, l->port) || fsh_sim_is_partitioned(cli->host, cli->port, srv->host, srv->port)) : 0;
    if (l->closed || part || !cli || cli->closed) {
      if (cli && !cli->closed && cli->connect_state == 1) {
        cli->connect_state = 2;
        cli->connect_errno = l->closed ? ECONNREFUSED : EHOSTUNREACH;
        fsh_sim_wake_all(&cli->waiters);
      }
      fsh_rt_socket_release(srv_sock);
    } else {
      if (l->accept_count == l->accept_cap) {
        int64_t cap = l->accept_cap ? l->accept_cap * 2 : 16;
        fsh_socket **q = malloc((size_t)cap * sizeof(fsh_socket *));
        for (int64_t i = 0; i < l->accept_count; i++) q[i] = l->accept_q[(l->accept_head + i) % l->accept_cap];
        free(l->accept_q);
        l->accept_q = q;
        l->accept_head = 0;
        l->accept_cap = cap;
      }
      l->accept_q[(l->accept_head + l->accept_count) % l->accept_cap] = srv_sock;
      l->accept_count++;
      cli->connect_state = 0;
      fsh_sim_wake_all(&l->waiters);
      fsh_sim_wake_all(&cli->waiters);
    }
    fsh_sim_sock_release(l);
  } else if (ev.kind == FSH_SIM_EV_CONN_FAIL) {
    fsh_sim_sock *cli = ev.dst;
    if (!cli->closed && cli->connect_state == 1) {
      cli->connect_state = 2;
      cli->connect_errno = ev.err;
      fsh_sim_wake_all(&cli->waiters);
    }
    fsh_sim_sock_release(cli);
  } else if (ev.kind == FSH_SIM_EV_DATA) {
    fsh_sim_sock *dst = ev.dst;
    if (!dst->closed && !dst->peer_reset && ev.len > 0) {
      if (fsh_sim_is_partitioned(dst->peer_host, dst->peer_port, dst->host, dst->port)) {
        dst->peer_reset = 1;
        fsh_sim_wake_all(&dst->waiters);
      } else {
        if (dst->rx_head + dst->rx_len + ev.len > dst->rx_cap) {
          if (dst->rx_head > 0 && dst->rx_len > 0) memmove(dst->rx, dst->rx + dst->rx_head, (size_t)dst->rx_len);
          dst->rx_head = 0;
          if (dst->rx_len + ev.len > dst->rx_cap) {
            int64_t cap = dst->rx_cap ? dst->rx_cap * 2 : 4096;
            while (cap < dst->rx_len + ev.len) cap *= 2;
            dst->rx = realloc(dst->rx, (size_t)cap);
            dst->rx_cap = cap;
          }
        }
        memcpy(dst->rx + dst->rx_head + dst->rx_len, ev.data, (size_t)ev.len);
        dst->rx_len += ev.len;
        fsh_sim_wake_all(&dst->waiters);
      }
    }
    free(ev.data);
    fsh_sim_sock_release(dst);
  } else if (ev.kind == FSH_SIM_EV_EOF) {
    fsh_sim_sock *dst = ev.dst;
    if (!dst->closed) {
      dst->peer_eof = 1;
      fsh_sim_wake_all(&dst->waiters);
    }
    fsh_sim_sock_release(dst);
  } else if (ev.kind == FSH_SIM_EV_RESET) {
    fsh_sim_sock *dst = ev.dst;
    if (!dst->closed) {
      dst->peer_reset = 1;
      fsh_sim_wake_all(&dst->waiters);
    }
    fsh_sim_sock_release(dst);
  }
}

static void fsh_sim_fire_due(void) {
  for (;;) {
    int has_t = fsh_timer_count > 0 && fsh_timers[0].deadline <= fsh_sim_now_ns;
    int has_e = fsh_sim_event_count > 0 && fsh_sim_events[0].deliver_at <= fsh_sim_now_ns;
    if (!has_t && !has_e) break;
    int take_t = 0;
    if (has_t && !has_e) take_t = 1;
    else if (has_t && has_e) {
      take_t = fsh_timers[0].deadline < fsh_sim_events[0].deliver_at ||
        (fsh_timers[0].deadline == fsh_sim_events[0].deliver_at && fsh_timers[0].seq < fsh_sim_events[0].seq);
    }
    if (take_t) {
      fsh_timer due = fsh_timer_take();
      fsh_timer_fire(due, 1);
    } else {
      fsh_sim_event ev = fsh_sim_event_pop();
      fsh_sim_deliver_event(ev);
    }
  }
}

static int fsh_sim_next_event_ns(int64_t *out) {
  int found = 0;
  int64_t best = 0;
  if (fsh_timer_count > 0) {
    best = fsh_timers[0].deadline;
    found = 1;
  }
  if (fsh_sim_event_count > 0 && (!found || fsh_sim_events[0].deliver_at < best)) {
    best = fsh_sim_events[0].deliver_at;
    found = 1;
  }
  if (found) *out = best;
  return found;
}

static void fsh_sim_drain_events(void) {
  while (fsh_sim_event_count > 0) {
    fsh_sim_event ev = fsh_sim_event_pop();
    free(ev.data);
    if (ev.conn) fsh_rt_socket_release(ev.conn);
    if (ev.dst) fsh_sim_sock_release(ev.dst);
  }
  free(fsh_sim_events);
  fsh_sim_events = NULL;
  fsh_sim_event_cap = 0;
}

static void fsh_sim_free_globals(void) {
  free(fsh_sim_ready);
  fsh_sim_ready = NULL;
  fsh_sim_ready_count = fsh_sim_ready_cap = 0;
  free(fsh_sim_listeners);
  fsh_sim_listeners = NULL;
  fsh_sim_listener_count = fsh_sim_listener_cap = 0;
  free(fsh_sim_partitions);
  fsh_sim_partitions = NULL;
  fsh_sim_partition_count = fsh_sim_partition_cap = 0;
}

static int fsh_sim_normalize_host(fsh_str *host, int64_t port, char out[64], int allow_localhost, fsh_str **message) {
  char *text = fsh_rt_str_cstring(host);
  if (allow_localhost && text && strcmp(text, "localhost") == 0) {
    fsh_rt_free(text);
    if (port < 0 || port > 65535) {
      struct sockaddr_storage dummy;
      fsh_address(host, port, &dummy, message);
      return 0;
    }
    snprintf(out, 64, "127.0.0.1");
    return 1;
  }
  fsh_rt_free(text);
  struct sockaddr_storage at;
  if (!fsh_address(host, port, &at, message)) return 0;
  if (at.ss_family == AF_INET) {
    inet_ntop(AF_INET, &((struct sockaddr_in *)&at)->sin_addr, out, 64);
  } else {
    inet_ntop(AF_INET6, &((struct sockaddr_in6 *)&at)->sin6_addr, out, 64);
  }
  return 1;
}

// Public C entry points for the std:sim module.
int32_t fsh_rt_sim_enabled(void) {
  fsh_sim_init();
  return FSH_VIRTUAL;
}

uint64_t fsh_rt_sim_seed(void) {
  fsh_sim_init();
  return fsh_sim_seed_val;
}

int64_t fsh_rt_sim_now(void) {
  fsh_sim_init();
  return FSH_VIRTUAL ? fsh_sim_now_ns / 1000000 : fsh_rt_now_ms();
}

void fsh_rt_sim_advance(int64_t ms) {
  fsh_sim_init();
  if (!FSH_VIRTUAL || ms <= 0) return;
  if (ms > (INT64_MAX - fsh_sim_now_ns) / 1000000) fsh_sim_now_ns = INT64_MAX;
  else fsh_sim_now_ns += ms * 1000000LL;
  fsh_sim_fire_due();
}

void fsh_rt_sim_partition(const char *a, const char *b) {
  fsh_sim_init();
  if (!FSH_VIRTUAL || !a || !b) return;
  char ka[96], kb[96];
  snprintf(ka, sizeof ka, "%s", a);
  snprintf(kb, sizeof kb, "%s", b);
  for (int64_t i = 0; i < fsh_sim_partition_count; i++) {
    if ((strcmp(fsh_sim_partitions[i].a, ka) == 0 && strcmp(fsh_sim_partitions[i].b, kb) == 0) ||
        (strcmp(fsh_sim_partitions[i].a, kb) == 0 && strcmp(fsh_sim_partitions[i].b, ka) == 0)) {
      return;
    }
  }
  if (fsh_sim_partition_count == fsh_sim_partition_cap) {
    int64_t cap = fsh_sim_partition_cap ? fsh_sim_partition_cap * 2 : 8;
    fsh_sim_partitions = realloc(fsh_sim_partitions, (size_t)cap * sizeof(fsh_sim_partition_rule));
    fsh_sim_partition_cap = cap;
  }
  snprintf(fsh_sim_partitions[fsh_sim_partition_count].a, sizeof fsh_sim_partitions[0].a, "%s", ka);
  snprintf(fsh_sim_partitions[fsh_sim_partition_count].b, sizeof fsh_sim_partitions[0].b, "%s", kb);
  fsh_sim_partition_count++;
}

void fsh_rt_sim_heal(const char *a, const char *b) {
  fsh_sim_init();
  if (!FSH_VIRTUAL || !a || !b) return;
  char ka[96], kb[96];
  snprintf(ka, sizeof ka, "%s", a);
  snprintf(kb, sizeof kb, "%s", b);
  for (int64_t i = 0; i < fsh_sim_partition_count;) {
    if ((strcmp(fsh_sim_partitions[i].a, ka) == 0 && strcmp(fsh_sim_partitions[i].b, kb) == 0) ||
        (strcmp(fsh_sim_partitions[i].a, kb) == 0 && strcmp(fsh_sim_partitions[i].b, ka) == 0)) {
      fsh_sim_partitions[i] = fsh_sim_partitions[--fsh_sim_partition_count];
    } else {
      i++;
    }
  }
}

void fsh_rt_sim_set_delay(int64_t min_ms, int64_t max_ms) {
  fsh_sim_init();
  if (!FSH_VIRTUAL) return;
  if (min_ms < 0) min_ms = 0;
  if (max_ms < min_ms) max_ms = min_ms;
  fsh_sim_delay_min_ms = min_ms;
  fsh_sim_delay_max_ms = max_ms;
}

void fsh_rt_sim_set_drop_rate(double rate) {
  fsh_sim_init();
  if (!FSH_VIRTUAL) return;
  if (isnan(rate) || rate < 0.0) rate = 0.0;
  if (rate > 1.0) rate = 1.0;
  fsh_sim_drop_rate = rate;
}

void fsh_rt_sim_reset_faults(void) {
  fsh_sim_init();
  if (!FSH_VIRTUAL) return;
  fsh_sim_partition_count = 0;
  fsh_sim_delay_min_ms = 0;
  fsh_sim_delay_max_ms = 0;
  fsh_sim_drop_rate = 0.0;
}

// A restart: serve's TCP listener handed to a new copy of the program, named to it in
// FISH_LISTEN_FDS, with FISH_READY_FD the pipe it says on that it listens. The old process stops
// accepting only once it has, so no connection is refused in between.

// The port a descriptor listens on for TCP, or -1 when it isn't a listening TCP socket.
static int64_t fsh_listening_port(int fd) {
  int listening = 0;
  socklen_t n = sizeof listening;
  struct sockaddr_storage at;
  socklen_t size = sizeof at;
  // macOS answers SO_ACCEPTCONN with ENOPROTOOPT; there, a stream socket with no peer listens.
  if (getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &listening, &n) < 0) {
    int type = 0;
    socklen_t typed = sizeof type;
    struct sockaddr_storage peer;
    socklen_t peer_size = sizeof peer;
    listening = getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &typed) == 0 && type == SOCK_STREAM && getpeername(fd, (struct sockaddr *)&peer, &peer_size) < 0 && errno == ENOTCONN;
  }
  if (!listening) return -1;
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
  fflush(NULL);
  pid_t pid = 0;
  int failure = posix_spawn(&pid, fsh_exe, &actions, &attributes, argv, envp);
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

// 'TcpListener.bind(host, port)': listening at once, or 5 with the reason.
int32_t fsh_rt_tcp_bind(fsh_str *host, int64_t port, fsh_socket **out, fsh_str **message) {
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
  if (inherited >= 0) {
    *out = fsh_socket_new(inherited);
    return 1;
  }
  struct sockaddr_storage at;
  if (!fsh_address(host, port, &at, message)) return 5;
  int fd = socket(at.ss_family, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) return fsh_io_failed(message, "can't make a socket", "socket");
  int on = 1, off = 0;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
  // "::" takes IPv4 clients too, unless asked for IPv6 only.
  if (at.ss_family == AF_INET6) setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof off);
  if (bind(fd, (struct sockaddr *)&at, FSH_ADDRESS_SIZE(&at)) < 0 || listen(fd, 128) < 0) {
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
    fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_EOF, 0, s->peer, NULL, NULL, 0 });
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
    *host = fsh_rt_str_from_cstring(peer ? s->sim->peer_host : s->sim->host);
    *port = peer ? s->sim->peer_port : s->sim->port;
    return 1;
  }
  struct sockaddr_storage at;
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
  struct sockaddr_storage at;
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
  while ((fd = FSH_ACCEPT(listener->fd)) < 0 && (errno == EINTR || errno == ECONNABORTED || errno == EPROTO)) {}
  if (fd >= 0) {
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

// A task's wait on a socket was aborted: it is no longer woken when the socket is ready. A
// connect aborted before its first poll has no socket yet.
void fsh_rt_socket_leave(fsh_socket *s, fsh_task *task) {
  if (!s) return;
  fsh_connect_untimed(s, task);
  if (s->read_deadline) {
    fsh_timer_cancel(task, &s->read_deadline, NULL);
    s->read_deadline = 0;
  }
  if (s->write_deadline) {
    fsh_timer_cancel(task, &s->write_deadline, NULL);
    s->write_deadline = 0;
  }
  if (s->sim) {
    fsh_waiters *w = &s->sim->waiters;
    for (fsh_waiter *n = w->head; n;) {
      fsh_waiter *next = n->next;
      if (n->task == task) fsh_task_release(fsh_waiter_out(w, n, NULL));
      n = next;
    }
    return;
  }
  pthread_mutex_t *lock = fsh_io_lock_of(s->fd);
  pthread_mutex_lock(lock);
  fsh_interests *in = fsh_io_interests(s->fd, 0);
  int32_t count = 0;
  for (int32_t i = 0; in && i < in->count;) {
    if (in->items[i].task != task) { i++; continue; }
    count++;
    in->items[i] = in->items[--in->count];
  }
  pthread_mutex_unlock(lock);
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

// A read or write past its stream's timeout fails with ETIMEDOUT, as Rust's set_read_timeout makes
// a blocking one fail: its first wait sets the deadline and a timer to wake the task by it, and a
// poll past the deadline leaves the socket's waiters. r is the poll's outcome, 0 while it waits;
// once it is done the timer is taken off.
static int32_t fsh_socket_timed(fsh_socket *s, int32_t r, int64_t timeout, int64_t *deadline, fsh_task *task, const char *doing, const char *call, fsh_str **message) {
  if (r != 0 || !timeout) {
    if (*deadline) {
      fsh_timer_cancel(task, deadline, NULL);
      *deadline = 0;
    }
    return r;
  }
  int64_t now = fsh_now();
  if (!*deadline) {
    *deadline = timeout > INT64_MAX - now ? INT64_MAX : now + timeout;
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timer_add(*deadline, task, NULL, deadline);
    return 0;
  }
  if (now < *deadline) return 0;
  fsh_timer_cancel(task, deadline, NULL);
  *deadline = 0;
  fsh_rt_socket_leave(s, task);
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

int32_t fsh_rt_tcp_read(fsh_socket *s, int64_t max, fsh_task *task, fsh_array *out, fsh_str **message) {
  int32_t r = fsh_tcp_read_once(s, max, task, out, message);
  return fsh_socket_timed(s, r, s->read_timeout, &s->read_deadline, task, "can't read", "read", message);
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
      int64_t at = fsh_sim_next_deliver_at(st);
      if (fsh_sim_is_partitioned(st->host, st->port, st->peer->host, st->peer->port)) {
        st->peer_reset = 1;
        fsh_sim_sock_retain(st->peer);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_RESET, 0, st->peer, NULL, NULL, 0 });
        errno = EHOSTUNREACH;
        return fsh_io_failed(message, "can't write", "write");
      }
      if (fsh_sim_should_drop()) {
        st->peer_reset = 1;
        fsh_sim_sock_retain(st->peer);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_RESET, 0, st->peer, NULL, NULL, 0 });
        errno = ECONNRESET;
        return fsh_io_failed(message, "can't write", "write");
      }
      uint8_t *buf = malloc((size_t)len);
      memcpy(buf, bytes->data + *written, (size_t)len);
      fsh_sim_sock_retain(st->peer);
      fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_DATA, 0, st->peer, NULL, buf, len });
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

int32_t fsh_rt_tcp_write(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, fsh_str **message) {
  int32_t r = fsh_tcp_write_once(s, bytes, written, task, message);
  return fsh_socket_timed(s, r, s->write_timeout, &s->write_deadline, task, "can't write", "write", message);
}

// Starts connecting a new socket to an address, into *socket_at, or 5 with the reason.
static int32_t fsh_connect_start(fsh_socket **socket_at, struct sockaddr_storage *at, fsh_str **message) {
  int fd = socket(at->ss_family, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) return fsh_io_failed(message, "can't make a socket", "socket");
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
      const char *local_host = strchr(target_host, ':') != NULL ? "::1" : "127.0.0.1";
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
      int64_t delay_ns = fsh_sim_sample_delay_ns();
      int64_t at = fsh_sim_now_ns + delay_ns;
      int64_t min_fail_at = fsh_sim_now_ns > INT64_MAX - 1000000LL ? INT64_MAX : fsh_sim_now_ns + 1000000LL;
      int part = l && (fsh_sim_is_partitioned(cli->host, cli->port, l->host, l->port) || fsh_sim_is_partitioned(cli->host, cli->port, target_host, (uint16_t)port));
      if (!l) {
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_CONN_FAIL, ECONNREFUSED, cli, NULL, NULL, 0 });
      } else if (part) {
        int64_t fail_at = delay_ns > 0 ? at : min_fail_at;
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ fail_at, 0, FSH_SIM_EV_CONN_FAIL, EHOSTUNREACH, cli, NULL, NULL, 0 });
      } else if (fsh_sim_should_drop()) {
        int64_t fail_at = delay_ns > 0 ? at : min_fail_at;
        fsh_sim_sock_retain(cli);
        fsh_sim_event_push((fsh_sim_event){ fail_at, 0, FSH_SIM_EV_CONN_FAIL, ECONNRESET, cli, NULL, NULL, 0 });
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
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_ACCEPT, 0, l, srv_sock, NULL, 0 });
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
    struct sockaddr_storage at;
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
      struct sockaddr_storage peer;
      socklen_t peer_size = sizeof peer;
      if (getpeername(s->fd, (struct sockaddr *)&peer, &peer_size) == 0) break;
      if (errno == ENOTCONN && (!s->deadline || fsh_now() < s->deadline)) {
        fsh_io_wait(s->fd, 1, task);
        fsh_task_wait(task, "tcp.connect", 0);
        return 0;
      }
      // Past its deadline the attempt gives way to the next address. A refusal that lands after
      // SO_ERROR was read shows on macOS as getpeername's EINVAL, with SO_ERROR holding the reason.
      error = errno == ENOTCONN ? ETIMEDOUT : errno;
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
  if (fsh_sim_active) {
    errno = ENOTSUP;
    return fsh_io_failed(message, "Unix sockets are not supported in simulation mode", "listen");
  }
  struct sockaddr_un at;
  char *text = fsh_unix_address(path, &at, "listen", message);
  if (!text) return 5;
  int fd = socket(AF_UNIX, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  int32_t failed = 0;
  if (fd < 0) failed = fsh_unix_failed(message, "can't make a socket", "socket", text);
  else if (bind(fd, (struct sockaddr *)&at, sizeof at) < 0 || listen(fd, 128) < 0) {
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
  if (fsh_sim_active) {
    errno = ENOTSUP;
    return fsh_io_failed(message, "Unix sockets are not supported in simulation mode", "connect");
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
  if (text) unlink(text);
  fsh_rt_free(text);
}

// A datagram's address, as fsh_address reads it, with the failing call named; an IPv4 address
// meant for a socket bound to IPv6 is mapped, as "::" takes IPv4 peers too.
static int fsh_udp_address(fsh_socket *s, fsh_str *host, int64_t port, struct sockaddr_storage *at, const char *syscall, fsh_str **message) {
  if (!fsh_address(host, port, at, message)) {
    fsh_rt_str_release(message[2]);
    message[2] = fsh_rt_str_from_cstring(syscall);
    return 0;
  }
  struct sockaddr_storage own;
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
  if (fsh_sim_active) {
    errno = ENOTSUP;
    return fsh_io_failed(message, "UDP sockets are not supported in simulation mode", "bind");
  }
  struct sockaddr_storage at;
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
  struct sockaddr_storage at;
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
#ifdef SO_BROADCAST
  if (which == 0) return setsockopt(s->fd, SOL_SOCKET, SO_BROADCAST, (const void *)&on, sizeof on) == 0 ? 1 : fsh_io_failed(message, "can't set broadcast", "setsockopt");
#else
  if (which == 0) return fsh_io_parts(message, "this system has no broadcast sockets", "ENOSYS", "setsockopt", NULL);
#endif
  if (which == 1 || which == 2) {
    if (which == 1 && (value < 0 || value > 255)) return fsh_io_parts(message, "a multicast TTL is from 0 to 255", "EINVAL", "setsockopt", NULL);
    struct sockaddr_storage own;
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
  struct sockaddr_storage at;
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
  // 65536 bytes hold the largest UDP payload, so no datagram is cut short.
  char buffer[65536];
  struct sockaddr_storage from;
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

// Another reference to a JoinHandle's task, where the compiler copies one it then drops.
void fsh_rt_handle_retain(fsh_task *t) {
  if (t) __atomic_fetch_add(&t->refs, 1, __ATOMIC_RELAXED);
}

// 'handle.abort()': the task is dropped where it waits, at its next poll, which a wake brings on
// now unless it is being polled, and ends aborted; a finished task is left as it is. As tokio's
// abort, a task can't be stopped in the middle of a poll, nor a blocking one once it runs.
void fsh_rt_task_abort(fsh_task *t) {
  if (!t) return;
  __atomic_store_n(&t->aborted, 1, __ATOMIC_RELEASE);
  fsh_rt_wake(t);
}

// 'handle.isFinished': whether the task is done, however it ended.
int32_t fsh_rt_task_finished(fsh_task *t) {
  return t && __atomic_load_n(&t->state, __ATOMIC_ACQUIRE) == FSH_DONE;
}

// Drops a JoinHandle: its task runs on, detached, until it is done or the runtime stops.
void fsh_rt_handle_drop(fsh_task *t) {
  if (t) fsh_task_release(t);
}

// Task inspector: thread-safe live snapshots of active tasks formatted as JSON, plain text, or
// HTML. Every internal buffer uses malloc/free so inspecting never triggers runtime leak counts.
typedef struct {
  int64_t id;
  const char *name;
  int32_t state;
  int32_t blocking;
  const char *awaiting;
  const char *await_site;
  int64_t await_target;
  int64_t age_ms;
  const char *spawn_site;
  int64_t polls;
} fsh_task_snap;

typedef struct { char *data; size_t len, cap; int failed; } fsh_buf;

static void fsh_buf_grow(fsh_buf *b, size_t need) {
  if (b->failed) return;
  if (need > SIZE_MAX - b->len - 1) {
    free(b->data);
    b->data = NULL;
    b->len = b->cap = 0;
    b->failed = 1;
    return;
  }
  size_t required = b->len + need + 1;
  if (required <= b->cap) return;
  size_t cap = b->cap ? b->cap : 256;
  while (cap < required) {
    if (cap > SIZE_MAX / 2) { cap = required; break; }
    cap *= 2;
  }
  char *next = realloc(b->data, cap);
  if (!next) {
    free(b->data);
    b->data = NULL;
    b->len = b->cap = 0;
    b->failed = 1;
    return;
  }
  b->data = next;
  b->cap = cap;
}

static void fsh_buf_putn(fsh_buf *b, const char *s, size_t n) {
  fsh_buf_grow(b, n);
  if (b->failed || !b->data) return;
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = 0;
}

static void fsh_buf_puts(fsh_buf *b, const char *s) {
  if (s) fsh_buf_putn(b, s, strlen(s));
}

static void fsh_buf_printf(fsh_buf *b, const char *fmt, ...) {
  char tmp[256];
  va_list ap, ap2;
  va_start(ap, fmt);
  va_copy(ap2, ap);
  int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
  va_end(ap);
  if (n >= 0 && (size_t)n < sizeof tmp) {
    fsh_buf_putn(b, tmp, (size_t)n);
  } else if (n > 0) {
    char *big = malloc((size_t)n + 1);
    if (big) {
      vsnprintf(big, (size_t)n + 1, fmt, ap2);
      fsh_buf_putn(b, big, (size_t)n);
      free(big);
    }
  }
  va_end(ap2);
}

static void fsh_buf_json(fsh_buf *b, const char *s) {
  fsh_buf_putn(b, "\"", 1);
  if (s) {
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
      if (*p == '"') fsh_buf_putn(b, "\\\"", 2);
      else if (*p == '\\') fsh_buf_putn(b, "\\\\", 2);
      else if (*p == '\n') fsh_buf_putn(b, "\\n", 2);
      else if (*p == '\r') fsh_buf_putn(b, "\\r", 2);
      else if (*p == '\t') fsh_buf_putn(b, "\\t", 2);
      else if (*p < 0x20) fsh_buf_printf(b, "\\u%04x", (unsigned)*p);
      else fsh_buf_putn(b, (const char *)p, 1);
    }
  }
  fsh_buf_putn(b, "\"", 1);
}

static void fsh_buf_html(fsh_buf *b, const char *s) {
  if (!s) return;
  for (const char *p = s; *p; p++) {
    if (*p == '&') fsh_buf_puts(b, "&amp;");
    else if (*p == '<') fsh_buf_puts(b, "&lt;");
    else if (*p == '>') fsh_buf_puts(b, "&gt;");
    else if (*p == '"') fsh_buf_puts(b, "&quot;");
    else fsh_buf_putn(b, p, 1);
  }
}

static int fsh_snap_cmp(const void *a, const void *b) {
  int64_t x = ((const fsh_task_snap *)a)->id;
  int64_t y = ((const fsh_task_snap *)b)->id;
  return x < y ? -1 : x > y ? 1 : 0;
}

static const char *fsh_state_label(int32_t state) {
  switch (state) {
    case FSH_RUNNING: return "running";
    case FSH_QUEUED:
    case FSH_NOTIFIED: return "runnable";
    case FSH_IDLE: return "waiting";
    default: return "done";
  }
}

static void fsh_await_label(char *out, size_t size, const fsh_task_snap *s) {
  if (!s->awaiting || !s->awaiting[0]) {
    out[0] = 0;
    return;
  }
  if (s->await_target > 0) snprintf(out, size, "%s #%lld", s->awaiting, (long long)s->await_target);
  else snprintf(out, size, "%s", s->awaiting);
}

// Copies every alive task's metadata under every list's lock, then sorts by task id.
static fsh_task_snap *fsh_tasks_snapshot(int64_t *count_out) {
  for (int s = 0; s < FSH_ALIVE_SHARDS; s++) pthread_mutex_lock(&fsh_alive[s].lock);
  int64_t n = 0;
  for (int s = 0; s < FSH_ALIVE_SHARDS; s++) for (fsh_task *t = fsh_alive[s].head; t; t = t->next) n++;
  fsh_task_snap *snaps = n > 0 ? malloc((size_t)n * sizeof(fsh_task_snap)) : NULL;
  int64_t now = fsh_now();
  int64_t i = 0;
  for (int sh = 0; snaps && sh < FSH_ALIVE_SHARDS; sh++) {
    for (fsh_task *t = fsh_alive[sh].head; t && i < n; t = t->next, i++) {
      int32_t state = __atomic_load_n(&t->state, __ATOMIC_ACQUIRE);
      const char *awaiting = NULL;
      const char *await_site = NULL;
      int64_t target = 0;
      if (state == FSH_IDLE) {
        for (int tries = 0; tries < 8; tries++) {
          uint32_t s1 = __atomic_load_n(&t->wait_seq, __ATOMIC_ACQUIRE);
          if (s1 & 1u) continue;
          const char *w = __atomic_load_n(&t->awaiting, __ATOMIC_RELAXED);
          const char *as = __atomic_load_n(&t->await_site, __ATOMIC_RELAXED);
          int64_t tg = __atomic_load_n(&t->await_target, __ATOMIC_RELAXED);
          __atomic_thread_fence(__ATOMIC_ACQUIRE);
          uint32_t s2 = __atomic_load_n(&t->wait_seq, __ATOMIC_RELAXED);
          if (s1 == s2) {
            awaiting = w;
            await_site = as;
            target = tg;
            break;
          }
        }
      }
      int64_t age = now >= t->created_ns ? (now - t->created_ns) / 1000000 : 0;
      snaps[i] = (fsh_task_snap){
        t->id,
        t->name ? t->name : "",
        state,
        t->blocking,
        awaiting,
        await_site,
        target,
        age,
        t->spawn_site,
        __atomic_load_n(&t->polls, __ATOMIC_RELAXED),
      };
    }
  }
  for (int s = FSH_ALIVE_SHARDS - 1; s >= 0; s--) pthread_mutex_unlock(&fsh_alive[s].lock);
  if (snaps && i > 1) qsort(snaps, (size_t)i, sizeof(fsh_task_snap), fsh_snap_cmp);
  *count_out = i;
  return snaps;
}

char *fsh_rt_tasks_json(void) {
  int64_t n = 0;
  fsh_task_snap *snaps = fsh_tasks_snapshot(&n);
  fsh_buf b = { NULL, 0, 0 };
  fsh_buf_puts(&b, "[");
  for (int64_t i = 0; i < n; i++) {
    if (i > 0) fsh_buf_puts(&b, ",");
    char await_text[96];
    fsh_await_label(await_text, sizeof await_text, &snaps[i]);
    fsh_buf_printf(&b, "{\"id\":%lld,\"name\":", (long long)snaps[i].id);
    fsh_buf_json(&b, snaps[i].name);
    fsh_buf_puts(&b, ",\"state\":");
    fsh_buf_json(&b, fsh_state_label(snaps[i].state));
    fsh_buf_puts(&b, ",\"awaiting\":");
    fsh_buf_json(&b, await_text);
    fsh_buf_puts(&b, ",\"awaitSite\":");
    fsh_buf_json(&b, snaps[i].await_site ? snaps[i].await_site : "");
    fsh_buf_printf(&b, ",\"ageMs\":%lld,\"spawnSite\":", (long long)snaps[i].age_ms);
    fsh_buf_json(&b, snaps[i].spawn_site ? snaps[i].spawn_site : "");
    fsh_buf_printf(&b, ",\"blocking\":%s,\"polls\":%lld}", snaps[i].blocking ? "true" : "false", (long long)snaps[i].polls);
  }
  fsh_buf_puts(&b, "]");
  free(snaps);
  return b.data;
}

char *fsh_rt_tasks_table(void) {
  int64_t n = 0;
  fsh_task_snap *snaps = fsh_tasks_snapshot(&n);
  fsh_buf b = { NULL, 0, 0 };
  if (n == 0) {
    fsh_buf_puts(&b, "no live tasks\n");
    free(snaps);
    return b.data;
  }
  fsh_buf_printf(&b, "%-6s %-9s %-10s %-7s %-18s %-24s %s\n", "ID", "STATE", "AGE", "POLLS", "AWAITING", "NAME", "SPAWN SITE");
  for (int64_t i = 0; i < n; i++) {
    char await_text[96];
    fsh_await_label(await_text, sizeof await_text, &snaps[i]);
    char age_text[32];
    snprintf(age_text, sizeof age_text, "%lldms", (long long)snaps[i].age_ms);
    const char *what = await_text[0] ? await_text : "-";
    const char *name = snaps[i].name[0] ? snaps[i].name : "-";
    const char *site = snaps[i].spawn_site && snaps[i].spawn_site[0] ? snaps[i].spawn_site : "-";
    fsh_buf_printf(&b, "%-6lld %-9s %-10s %-7lld %-18s %-24s %s\n",
      (long long)snaps[i].id, fsh_state_label(snaps[i].state), age_text, (long long)snaps[i].polls, what, name, site);
  }
  free(snaps);
  return b.data;
}

void fsh_rt_tasks_free(char *p) {
  free(p);
}

static char *fsh_tasks_html(void) {
  int64_t n = 0;
  fsh_task_snap *snaps = fsh_tasks_snapshot(&n);
  fsh_buf b = { NULL, 0, 0 };
  fsh_buf_puts(&b,
    "<!doctype html><html><head><meta charset=\"utf-8\">"
    "<title>Fish Task Inspector</title>"
    "<noscript><meta http-equiv=\"refresh\" content=\"1\"></noscript>"
    "<style>"
    "body{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;margin:20px;color:#111;background:#fafafa}"
    "h1{font-size:16px;margin:0 0 8px}p{font-size:12px;color:#555;margin:0 0 12px}"
    "table{border-collapse:collapse;width:100%;font-size:13px;background:#fff}"
    "th,td{border:1px solid #ddd;padding:6px 8px;text-align:left;vertical-align:top}"
    "th{background:#f0f0f0}"
    "</style></head><body>"
    "<h1>Fish Task Inspector</h1>"
    "<p id=\"meta\">");
  fsh_buf_printf(&b, "%lld live task%s</p>", (long long)n, n == 1 ? "" : "s");
  fsh_buf_puts(&b,
    "<table><thead><tr>"
    "<th>ID</th><th>State</th><th>Age</th><th>Polls</th><th>Awaiting</th><th>Await Site</th><th>Name</th><th>Spawn Site</th><th>Pool</th>"
    "</tr></thead><tbody id=\"rows\">");
  for (int64_t i = 0; i < n; i++) {
    char await_text[96];
    fsh_await_label(await_text, sizeof await_text, &snaps[i]);
    fsh_buf_printf(&b, "<tr><td>%lld</td><td>", (long long)snaps[i].id);
    fsh_buf_html(&b, fsh_state_label(snaps[i].state));
    fsh_buf_printf(&b, "</td><td>%lldms</td><td>%lld</td><td>", (long long)snaps[i].age_ms, (long long)snaps[i].polls);
    fsh_buf_html(&b, await_text[0] ? await_text : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_html(&b, snaps[i].await_site && snaps[i].await_site[0] ? snaps[i].await_site : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_html(&b, snaps[i].name[0] ? snaps[i].name : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_html(&b, snaps[i].spawn_site && snaps[i].spawn_site[0] ? snaps[i].spawn_site : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_puts(&b, snaps[i].blocking ? "blocking" : "worker");
    fsh_buf_puts(&b, "</td></tr>");
  }
  fsh_buf_puts(&b,
    "</tbody></table>"
    "<script>"
    "function cell(tr,v){var td=document.createElement('td');td.textContent=v;tr.appendChild(td);}"
    "function tick(){fetch('/tasks.json').then(function(r){return r.json();}).then(function(ts){"
    "var tb=document.getElementById('rows');tb.textContent='';"
    "document.getElementById('meta').textContent=ts.length+' live task'+(ts.length===1?'':'s');"
    "for(var i=0;i<ts.length;i++){var t=ts[i],tr=document.createElement('tr');"
    "cell(tr,String(t.id));cell(tr,t.state);cell(tr,t.ageMs+'ms');cell(tr,String(t.polls));"
    "cell(tr,t.awaiting||'-');cell(tr,t.awaitSite||'-');cell(tr,t.name||'-');"
    "cell(tr,t.spawnSite||'-');cell(tr,t.blocking?'blocking':'worker');tb.appendChild(tr);}"
    "}).catch(function(){});}"
    "setInterval(tick,500);"
    "</script></body></html>\n");
  free(snaps);
  return b.data;
}

static int fsh_inspect_fd = -1;
static int fsh_inspect_pipe[2] = { -1, -1 };
static pthread_t fsh_inspect_thread;
static int fsh_inspect_running = 0;
static int32_t fsh_inspect_stopping = 0;
static char fsh_inspect_host[64] = "127.0.0.1";

static void fsh_inspect_write_all(int fd, const char *data, size_t len, int64_t deadline) {
  size_t off = 0;
  while (off < len && !__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE) && fsh_now() < deadline) {
#ifdef MSG_NOSIGNAL
    ssize_t n = send(fd, data + off, len - off, MSG_NOSIGNAL);
#else
    ssize_t n = send(fd, data + off, len - off, 0);
#endif
    if (n > 0) { off += (size_t)n; continue; }
    if (n < 0 && errno == EINTR) continue;
    break;
  }
}

static void fsh_inspect_reply(int fd, const char *status, const char *type, const char *body, size_t len) {
  char head[256];
  int hlen = snprintf(head, sizeof head,
    "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
    status, type, len);
  int64_t deadline = fsh_now() + 2000000000LL;
  if (hlen > 0 && (size_t)hlen < sizeof head) fsh_inspect_write_all(fd, head, (size_t)hlen, deadline);
  if (body && len > 0) fsh_inspect_write_all(fd, body, len, deadline);
}

static int fsh_ascii_ieq(const char *a, const char *b, size_t n) {
  for (size_t i = 0; i < n; i++) {
    unsigned char ca = (unsigned char)a[i], cb = (unsigned char)b[i];
    if (ca >= 'A' && ca <= 'Z') ca += 32;
    if (cb >= 'A' && cb <= 'Z') cb += 32;
    if (ca != cb) return 0;
  }
  return 1;
}

// Guards against DNS rebinding from untrusted browser origins by requiring Host to match
// loopback or the configured bind host.
static int fsh_inspect_host_ok(const char *req) {
  const char *p = strchr(req, '\n');
  while (p) {
    p++;
    if (*p == '\r' || *p == '\n' || !*p) break;
    if (fsh_ascii_ieq(p, "host:", 5)) {
      const char *v = p + 5;
      while (*v == ' ' || *v == '\t') v++;
      const char *e = v;
      while (*e && *e != '\r' && *e != '\n') e++;
      while (e > v && (e[-1] == ' ' || e[-1] == '\t')) e--;
      // Strip optional :port (handling bracketed IPv6 [::1]:port).
      const char *host_end = e;
      if (v < e && *v == '[') {
        const char *rb = memchr(v, ']', (size_t)(e - v));
        if (rb) host_end = rb + 1;
      } else {
        for (const char *c = v; c < e; c++) if (*c == ':') { host_end = c; break; }
      }
      size_t hlen = (size_t)(host_end - v);
      if (hlen == 9 && fsh_ascii_ieq(v, "localhost", 9)) return 1;
      if (hlen == 9 && memcmp(v, "127.0.0.1", 9) == 0) return 1;
      if (hlen == 5 && memcmp(v, "[::1]", 5) == 0) return 1;
      size_t blen = strlen(fsh_inspect_host);
      if (blen > 0 && hlen == blen && fsh_ascii_ieq(v, fsh_inspect_host, blen)) return 1;
      return 0;
    }
    p = strchr(p, '\n');
  }
  return 0;
}

static void fsh_inspect_handle(int c) {
  struct timeval tv = { 1, 0 };
  setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
#ifdef SO_NOSIGPIPE
  int on = 1;
  setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
  char req[8192];
  size_t total = 0;
  int complete = 0;
  int64_t deadline = fsh_now() + 1000000000LL;
  while (total < sizeof req - 1 && !__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE) && fsh_now() < deadline) {
    ssize_t n = recv(c, req + total, sizeof req - 1 - total, 0);
    if (n > 0) {
      if (memchr(req + total, 0, (size_t)n) != NULL) {
        const char *msg = "bad request\n";
        fsh_inspect_reply(c, "400 Bad Request", "text/plain; charset=utf-8", msg, strlen(msg));
        return;
      }
      total += (size_t)n;
      req[total] = 0;
      if (strstr(req, "\r\n\r\n") || strstr(req, "\n\n")) {
        complete = 1;
        break;
      }
      continue;
    }
    if (n < 0 && errno == EINTR) continue;
    break;
  }
  if (total == 0) return;
  if (!complete) {
    if (total == sizeof req - 1) {
      const char *msg = "request header fields too large\n";
      fsh_inspect_reply(c, "431 Request Header Fields Too Large", "text/plain; charset=utf-8", msg, strlen(msg));
    }
    return;
  }
  req[total] = 0;
  if (!fsh_inspect_host_ok(req)) {
    const char *msg = "forbidden host\n";
    fsh_inspect_reply(c, "403 Forbidden", "text/plain; charset=utf-8", msg, strlen(msg));
    return;
  }
  if (strncmp(req, "GET ", 4) != 0) {
    const char *msg = "method not allowed\n";
    fsh_inspect_reply(c, "405 Method Not Allowed", "text/plain; charset=utf-8", msg, strlen(msg));
    return;
  }
  char *path = req + 4;
  char *end = path;
  while (*end && *end != ' ' && *end != '?' && *end != '\r' && *end != '\n') end++;
  *end = 0;
  if (strcmp(path, "/") == 0) {
    char *html = fsh_tasks_html();
    fsh_inspect_reply(c, "200 OK", "text/html; charset=utf-8", html ? html : "", html ? strlen(html) : 0);
    free(html);
  } else if (strcmp(path, "/tasks.json") == 0 || strcmp(path, "/json") == 0) {
    char *json = fsh_rt_tasks_json();
    fsh_inspect_reply(c, "200 OK", "application/json", json ? json : "[]", json ? strlen(json) : 2);
    free(json);
  } else if (strcmp(path, "/tasks") == 0 || strcmp(path, "/text") == 0) {
    char *text = fsh_rt_tasks_table();
    fsh_inspect_reply(c, "200 OK", "text/plain; charset=utf-8", text ? text : "", text ? strlen(text) : 0);
    free(text);
  } else {
    const char *msg = "not found\n";
    fsh_inspect_reply(c, "404 Not Found", "text/plain; charset=utf-8", msg, strlen(msg));
  }
}

// Runs on a dedicated thread outside the worker pool so the inspector stays reachable even when
// every Fish worker is blocked.
static void *fsh_inspector_loop(void *arg) {
  (void)arg;
  while (!__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE)) {
    struct pollfd fds[2];
    fds[0].fd = fsh_inspect_fd;
    fds[0].events = POLLIN;
    fds[0].revents = 0;
    fds[1].fd = fsh_inspect_pipe[0];
    fds[1].events = POLLIN;
    fds[1].revents = 0;
    int r = poll(fds, 2, -1);
    if (r < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (fds[1].revents & (POLLIN | POLLHUP | POLLERR)) break;
    if (fds[0].revents & POLLIN) {
      while (!__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE)) {
        int c = FSH_ACCEPT(fsh_inspect_fd);
        if (c < 0) {
          if (errno == EINTR || errno == ECONNABORTED || errno == EPROTO) continue;
          break;
        }
        int fl = fcntl(c, F_GETFL, 0);
        if (fl >= 0) fcntl(c, F_SETFL, fl & ~O_NONBLOCK);
        fcntl(c, F_SETFD, FD_CLOEXEC);
        fsh_inspect_handle(c);
        shutdown(c, SHUT_WR);
        close(c);
      }
    }
  }
  return NULL;
}

static int fsh_inspect_parse_port(const char *s, int *out) {
  if (!s || !s[0]) return 0;
  long v = 0;
  for (const char *p = s; *p; p++) {
    if (*p < '0' || *p > '9') return 0;
    v = v * 10 + (*p - '0');
    if (v > 65535) return 0;
  }
  *out = (int)v;
  return 1;
}

static void fsh_inspector_start(void) {
  const char *spec = getenv("FISH_INSPECT");
  if (!spec || !spec[0] || strcmp(spec, "0") == 0 || strcmp(spec, "false") == 0) return;
  char host[64] = "127.0.0.1";
  int port = 9229;
  if (strcmp(spec, "1") == 0 || strcmp(spec, "true") == 0) {
    // Default loopback address and port.
  } else if (fsh_inspect_parse_port(spec, &port)) {
    // Port-only shorthand binds loopback.
  } else {
    const char *colon = strrchr(spec, ':');
    if (!colon || colon == spec || (size_t)(colon - spec) >= sizeof host || !fsh_inspect_parse_port(colon + 1, &port)) {
      fprintf(stderr, "fish inspector: invalid FISH_INSPECT '%s' (expected 1, <port>, or <host>:<port>)\n", spec);
      return;
    }
    memcpy(host, spec, (size_t)(colon - spec));
    host[colon - spec] = 0;
    if (strcmp(host, "localhost") == 0) strcpy(host, "127.0.0.1");
  }
  struct sockaddr_in addr;
  memset(&addr, 0, sizeof addr);
  addr.sin_family = AF_INET;
  addr.sin_port = htons((uint16_t)port);
  if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) {
    fprintf(stderr, "fish inspector: invalid FISH_INSPECT host '%s'\n", host);
    return;
  }
  if (pipe(fsh_inspect_pipe) != 0) {
    fprintf(stderr, "fish inspector: failed to create wakeup pipe\n");
    return;
  }
  fcntl(fsh_inspect_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_inspect_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_inspect_pipe[0], F_SETFL, O_NONBLOCK);
  fcntl(fsh_inspect_pipe[1], F_SETFL, O_NONBLOCK);
  int fd = socket(AF_INET, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) {
    fprintf(stderr, "fish inspector: failed to create socket\n");
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
    return;
  }
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  fcntl(fd, F_SETFL, O_NONBLOCK);
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
  if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(fd, 16) != 0) {
    fprintf(stderr, "fish inspector: failed to listen on %s:%d (%s)\n", host, port, strerror(errno));
    close(fd);
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
    return;
  }
  socklen_t alen = sizeof addr;
  int bound = port;
  if (getsockname(fd, (struct sockaddr *)&addr, &alen) == 0) bound = ntohs(addr.sin_port);
  snprintf(fsh_inspect_host, sizeof fsh_inspect_host, "%s", host);
  __atomic_store_n(&fsh_inspect_stopping, 0, __ATOMIC_RELEASE);
  fsh_inspect_fd = fd;
  if (pthread_create(&fsh_inspect_thread, NULL, fsh_inspector_loop, NULL) != 0) {
    close(fd);
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_fd = fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
    return;
  }
  fsh_inspect_running = 1;
  if ((ntohl(addr.sin_addr.s_addr) >> 24) != 127) {
    fprintf(stderr, "fish inspector: warning: binding non-loopback address %s:%d without authentication\n", host, bound);
  }
  fprintf(stderr, "fish inspector listening on http://%s:%d\n", host, bound);
  fflush(stderr);
}

static void fsh_inspector_stop(int detach) {
  if (!fsh_inspect_running) return;
  __atomic_store_n(&fsh_inspect_stopping, 1, __ATOMIC_RELEASE);
  char b = 1;
  ssize_t ignored = write(fsh_inspect_pipe[1], &b, 1);
  (void)ignored;
  if (detach) {
    pthread_detach(fsh_inspect_thread);
  } else {
    pthread_join(fsh_inspect_thread, NULL);
    close(fsh_inspect_fd);
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_fd = fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
  }
  fsh_inspect_running = 0;
}

#ifdef FSH_PROFILE
// Sampling profiler: a dedicated sampler thread sends SIGPROF to registered threads (main,
// async workers, and blocking pool threads). Each target's async-signal-safe handler walks its
// own fsh_rt_frames shadow stack into a lock-free ring buffer; the sampler drains the ring into
// an aggregated stack table and writes a folded-stack or interactive SVG flame graph on exit.
#define FSH_PROF_MAX_THREADS 1024
#define FSH_PROF_MAX_DEPTH 64
#define FSH_PROF_RING 4096

typedef struct {
  pthread_t tid;
  int32_t active;
} fsh_prof_slot;

typedef struct {
  int32_t depth;
  const char *names[FSH_PROF_MAX_DEPTH];
} fsh_prof_sample;

typedef struct {
  char *stack;
  uint64_t hash;
  uint64_t count;
} fsh_prof_entry;

static pthread_mutex_t fsh_prof_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_prof_cond = PTHREAD_COND_INITIALIZER;
static fsh_prof_slot fsh_prof_slots[FSH_PROF_MAX_THREADS];
// Separate 16 KB state array so fsh_prof_drain avoids scanning 2+ MB of sample payloads per tick.
static int32_t fsh_prof_states[FSH_PROF_RING];
static fsh_prof_sample fsh_prof_ring[FSH_PROF_RING];
static uint64_t fsh_prof_write = 0;
static int32_t fsh_prof_enabled = 0;
static int32_t fsh_prof_stopping = 0;
static int32_t fsh_prof_in_flight = 0;
static int32_t fsh_prof_started = 0;
static int fsh_prof_main_slot = -1;
static int64_t fsh_prof_hz = 997;
static int64_t fsh_prof_threads_seen = 0;
static char fsh_prof_out[1024] = "fish-profile.svg";
static pthread_t fsh_prof_thread;
static fsh_prof_entry *fsh_prof_entries = NULL;
static size_t fsh_prof_cap = 0;
static size_t fsh_prof_count = 0;
static uint64_t fsh_prof_total = 0;

static int fsh_prof_is_active(void) {
  return __atomic_load_n(&fsh_prof_enabled, __ATOMIC_ACQUIRE) != 0;
}

static int fsh_prof_register(void) {
  if (!__atomic_load_n(&fsh_prof_started, __ATOMIC_ACQUIRE) && !__atomic_load_n(&fsh_prof_enabled, __ATOMIC_ACQUIRE)) {
    // Allow main thread registration during constructor before fsh_prof_started flips to 1.
    if (fsh_prof_main_slot != -2) return -1;
  }
  // Force macOS Mach-O lazy TLV allocation on this thread before SIGPROF can arrive here.
  (void)__atomic_load_n(&fsh_rt_frames, __ATOMIC_RELAXED);
  pthread_mutex_lock(&fsh_prof_lock);
  int found = -1;
  for (int i = 0; i < FSH_PROF_MAX_THREADS; i++) {
    if (!fsh_prof_slots[i].active) {
      fsh_prof_slots[i].tid = pthread_self();
      fsh_prof_slots[i].active = 1;
      __atomic_fetch_add(&fsh_prof_threads_seen, 1, __ATOMIC_RELAXED);
      found = i;
      break;
    }
  }
  pthread_mutex_unlock(&fsh_prof_lock);
  return found;
}

static void fsh_prof_unregister(int slot) {
  if (slot < 0 || slot >= FSH_PROF_MAX_THREADS) return;
  pthread_mutex_lock(&fsh_prof_lock);
  fsh_prof_slots[slot].active = 0;
  pthread_mutex_unlock(&fsh_prof_lock);
}

static void fsh_prof_handler(int sig) {
  (void)sig;
  int saved_errno = errno;
  __atomic_fetch_add(&fsh_prof_in_flight, 1, __ATOMIC_SEQ_CST);
  if (__atomic_load_n(&fsh_prof_enabled, __ATOMIC_SEQ_CST)) {
    fsh_frame *f = __atomic_load_n(&fsh_rt_frames, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_ACQUIRE);
    if (f) {
      const char *tmp[FSH_PROF_MAX_DEPTH];
      int32_t depth = 0;
      while (f && depth < FSH_PROF_MAX_DEPTH) {
        tmp[depth++] = f->name ? f->name : "<unknown>";
        f = f->prev;
      }
      if (depth > 0) {
        uint64_t idx = __atomic_fetch_add(&fsh_prof_write, 1, __ATOMIC_RELAXED) & (FSH_PROF_RING - 1);
        int32_t expected = 0;
        if (__atomic_compare_exchange_n(&fsh_prof_states[idx], &expected, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
          fsh_prof_ring[idx].depth = depth;
          for (int32_t i = 0; i < depth; i++) fsh_prof_ring[idx].names[i] = tmp[depth - 1 - i];
          __atomic_store_n(&fsh_prof_states[idx], 2, __ATOMIC_RELEASE);
        }
      }
    }
  }
  __atomic_fetch_sub(&fsh_prof_in_flight, 1, __ATOMIC_SEQ_CST);
  errno = saved_errno;
}

static uint64_t fsh_prof_hash(const char *s) {
  uint64_t h = 14695981039346656037ULL;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
    h ^= (uint64_t)*p;
    h *= 1099511628211ULL;
  }
  return h;
}

static void fsh_prof_table_grow(void) {
  size_t new_cap = fsh_prof_cap ? fsh_prof_cap * 2 : 256;
  fsh_prof_entry *next = calloc(new_cap, sizeof(fsh_prof_entry));
  if (!next) return;
  for (size_t i = 0; i < fsh_prof_cap; i++) {
    if (!fsh_prof_entries[i].stack) continue;
    size_t mask = new_cap - 1;
    size_t pos = (size_t)(fsh_prof_entries[i].hash & mask);
    while (next[pos].stack) pos = (pos + 1) & mask;
    next[pos] = fsh_prof_entries[i];
  }
  free(fsh_prof_entries);
  fsh_prof_entries = next;
  fsh_prof_cap = new_cap;
}

static void fsh_prof_record(const char *const *names, int32_t depth) {
  size_t len = 0;
  for (int32_t i = 0; i < depth; i++) len += strlen(names[i]) + (i > 0 ? 1 : 0);
  char *stack = malloc(len + 1);
  if (!stack) return;
  char *w = stack;
  for (int32_t i = 0; i < depth; i++) {
    if (i > 0) *w++ = ';';
    size_t n = strlen(names[i]);
    memcpy(w, names[i], n);
    w += n;
  }
  *w = 0;
  uint64_t h = fsh_prof_hash(stack);
  if (fsh_prof_count * 2 >= fsh_prof_cap) fsh_prof_table_grow();
  if (!fsh_prof_entries || fsh_prof_cap == 0) { free(stack); return; }
  size_t mask = fsh_prof_cap - 1;
  size_t pos = (size_t)(h & mask);
  size_t checked = 0;
  while (fsh_prof_entries[pos].stack) {
    if (fsh_prof_entries[pos].hash == h && strcmp(fsh_prof_entries[pos].stack, stack) == 0) {
      fsh_prof_entries[pos].count++;
      fsh_prof_total++;
      free(stack);
      return;
    }
    if (++checked >= fsh_prof_cap) { free(stack); return; }
    pos = (pos + 1) & mask;
  }
  if (fsh_prof_count + 1 >= fsh_prof_cap) { free(stack); return; }
  fsh_prof_entries[pos].stack = stack;
  fsh_prof_entries[pos].hash = h;
  fsh_prof_entries[pos].count = 1;
  fsh_prof_count++;
  fsh_prof_total++;
}

static void fsh_prof_drain(void) {
  for (size_t i = 0; i < FSH_PROF_RING; i++) {
    if (__atomic_load_n(&fsh_prof_states[i], __ATOMIC_ACQUIRE) == 2) {
      int32_t d = fsh_prof_ring[i].depth;
      const char *names[FSH_PROF_MAX_DEPTH];
      if (d > FSH_PROF_MAX_DEPTH) d = FSH_PROF_MAX_DEPTH;
      for (int32_t k = 0; k < d; k++) names[k] = fsh_prof_ring[i].names[k];
      __atomic_store_n(&fsh_prof_states[i], 0, __ATOMIC_RELEASE);
      if (d > 0) fsh_prof_record(names, d);
    }
  }
}

static void *fsh_prof_sampler(void *arg) {
  (void)arg;
  sigset_t mask;
  sigemptyset(&mask);
  sigaddset(&mask, SIGPROF);
  pthread_sigmask(SIG_BLOCK, &mask, NULL);
  int64_t step_ns = 1000000000LL / fsh_prof_hz;
  if (step_ns < 100000LL) step_ns = 100000LL;
  for (;;) {
    pthread_mutex_lock(&fsh_prof_lock);
    if (fsh_prof_stopping) {
      pthread_mutex_unlock(&fsh_prof_lock);
      break;
    }
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_nsec += (long)step_ns;
    until.tv_sec += until.tv_nsec / 1000000000L;
    until.tv_nsec %= 1000000000L;
    pthread_cond_timedwait(&fsh_prof_cond, &fsh_prof_lock, &until);
    if (fsh_prof_stopping) {
      pthread_mutex_unlock(&fsh_prof_lock);
      break;
    }
    // Hold fsh_prof_lock while sending SIGPROF so no registered thread can unregister and exit
    // before pthread_kill runs; the handler never acquires fsh_prof_lock.
    for (int i = 0; i < FSH_PROF_MAX_THREADS; i++) {
      if (fsh_prof_slots[i].active) pthread_kill(fsh_prof_slots[i].tid, SIGPROF);
    }
    pthread_mutex_unlock(&fsh_prof_lock);
    fsh_prof_drain();
  }
  return NULL;
}

// Orders '\0' < ';' < all other bytes so children ("foo;bar") always sort immediately after their
// parent ("foo") rather than being split by sibling names like "foo2" or "foo.bar".
static int fsh_prof_entry_cmp(const void *a, const void *b) {
  const unsigned char *p = (const unsigned char *)((const fsh_prof_entry *)a)->stack;
  const unsigned char *q = (const unsigned char *)((const fsh_prof_entry *)b)->stack;
  while (*p && *p == *q) { p++; q++; }
  int ca = *p == 0 ? 0 : *p == ';' ? 1 : (int)*p + 2;
  int cb = *q == 0 ? 0 : *q == ';' ? 1 : (int)*q + 2;
  return ca < cb ? -1 : ca > cb ? 1 : 0;
}

static void fsh_buf_xml(fsh_buf *b, const char *s) {
  if (!s) return;
  for (const char *p = s; *p; p++) {
    if (*p == '&') fsh_buf_puts(b, "&amp;");
    else if (*p == '<') fsh_buf_puts(b, "&lt;");
    else if (*p == '>') fsh_buf_puts(b, "&gt;");
    else if (*p == '"') fsh_buf_puts(b, "&quot;");
    else if (*p == '\'') fsh_buf_puts(b, "&apos;");
    else fsh_buf_putn(b, p, 1);
  }
}

typedef struct {
  int32_t depth;
  uint64_t x_start;
  uint64_t samples;
  char *name;
} fsh_fg_rect;

typedef struct {
  char *name;
  uint64_t x_start;
  uint64_t samples;
} fsh_fg_open;

static void fsh_fg_push_rect(fsh_fg_rect **rects, size_t *count, size_t *cap, int32_t depth, uint64_t x_start, uint64_t samples, const char *name) {
  if (!name) return;
  if (*count == *cap) {
    size_t ncap = *cap ? *cap * 2 : 128;
    fsh_fg_rect *next = realloc(*rects, ncap * sizeof(fsh_fg_rect));
    if (!next) return;
    *rects = next;
    *cap = ncap;
  }
  char *copy = strdup(name);
  if (!copy) return;
  (*rects)[(*count)++] = (fsh_fg_rect){ depth, x_start, samples, copy };
}

static int fsh_prof_write_svg(FILE *fp, const fsh_prof_entry *sorted, size_t n, uint64_t total) {
  fsh_fg_rect *rects = NULL;
  size_t rcount = 0, rcap = 0;
  fsh_fg_open open[FSH_PROF_MAX_DEPTH];
  int32_t open_depth = 0;
  int32_t max_depth = 0;
  uint64_t cursor = 0;

  if (total > 0) {
    fsh_fg_push_rect(&rects, &rcount, &rcap, 0, 0, total, "all");
  }
  for (size_t i = 0; i < n; i++) {
    const char *parts[FSH_PROF_MAX_DEPTH];
    size_t plen[FSH_PROF_MAX_DEPTH];
    int32_t depth = 0;
    const char *p = sorted[i].stack;
    while (*p && depth < FSH_PROF_MAX_DEPTH) {
      const char *semi = strchr(p, ';');
      parts[depth] = p;
      plen[depth] = semi ? (size_t)(semi - p) : strlen(p);
      depth++;
      if (!semi) break;
      p = semi + 1;
    }
    if (depth > max_depth) max_depth = depth;
    int32_t common = 0;
    while (common < open_depth && common < depth &&
           strlen(open[common].name) == plen[common] &&
           memcmp(open[common].name, parts[common], plen[common]) == 0) {
      common++;
    }
    for (int32_t d = open_depth - 1; d >= common; d--) {
      fsh_fg_push_rect(&rects, &rcount, &rcap, d + 1, open[d].x_start, open[d].samples, open[d].name);
      free(open[d].name);
    }
    for (int32_t d = 0; d < common; d++) open[d].samples += sorted[i].count;
    int32_t opened = common;
    for (int32_t d = common; d < depth; d++) {
      char *copy = malloc(plen[d] + 1);
      if (!copy) break;
      memcpy(copy, parts[d], plen[d]);
      copy[plen[d]] = 0;
      open[d] = (fsh_fg_open){ copy, cursor, sorted[i].count };
      opened = d + 1;
    }
    open_depth = opened;
    cursor += sorted[i].count;
  }
  for (int32_t d = open_depth - 1; d >= 0; d--) {
    fsh_fg_push_rect(&rects, &rcount, &rcap, d + 1, open[d].x_start, open[d].samples, open[d].name);
    free(open[d].name);
  }

  int width = 1200;
  int pad = 10;
  int frame_h = 18;
  int header_h = 46;
  int footer_h = 26;
  int inner_w = width - pad * 2;
  int height = header_h + footer_h + (max_depth + 2) * frame_h;
  int base_y = height - footer_h;

  fsh_buf b = { NULL, 0, 0, 0 };
  fsh_buf_printf(&b,
    "<?xml version=\"1.0\" standalone=\"no\"?>\n"
    "<svg version=\"1.1\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\" xmlns=\"http://www.w3.org/2000/svg\">\n"
    "<style>"
    "text{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px;fill:#111}"
    ".fg{cursor:pointer}.fg:hover rect{stroke:#111;stroke-width:0.8}"
    "</style>\n"
    "<rect width=\"100%%\" height=\"100%%\" fill=\"#f8f8f5\"/>\n"
    "<text x=\"%d\" y=\"24\" style=\"font-size:16px;font-weight:bold\">Fish Flame Graph (%llu sample%s)</text>\n"
    "<text id=\"reset\" x=\"%d\" y=\"24\" text-anchor=\"end\" style=\"cursor:pointer;fill:#444;display:none\">Reset Zoom</text>\n",
    width, height, width, height, pad, (unsigned long long)total, total == 1 ? "" : "s", width - pad);

  if (total == 0) {
    fsh_buf_printf(&b, "<text x=\"%d\" y=\"%d\">No stack samples collected.</text>\n", pad, header_h + 18);
  } else {
    for (size_t i = 0; i < rcount; i++) {
      double x = pad + ((double)rects[i].x_start / (double)total) * inner_w;
      double w = ((double)rects[i].samples / (double)total) * inner_w;
      if (w < 0.1) continue;
      int y = base_y - (rects[i].depth + 1) * frame_h;
      double pct = 100.0 * (double)rects[i].samples / (double)total;
      uint64_t h = fsh_prof_hash(rects[i].name);
      int cr = rects[i].depth == 0 ? 225 : (int)(205 + (h % 50));
      int cg = rects[i].depth == 0 ? 190 : (int)(85 + ((h >> 8) % 125));
      int cb = rects[i].depth == 0 ? 140 : (int)(25 + ((h >> 16) % 55));
      fsh_buf_printf(&b, "<g class=\"fg\" data-x=\"%.6f\" data-w=\"%.6f\" data-d=\"%d\"><title>",
        (double)rects[i].x_start / (double)total, (double)rects[i].samples / (double)total, rects[i].depth);
      fsh_buf_xml(&b, rects[i].name);
      fsh_buf_printf(&b, " (%llu sample%s, %.2f%%)</title>", (unsigned long long)rects[i].samples, rects[i].samples == 1 ? "" : "s", pct);
      fsh_buf_printf(&b, "<rect x=\"%.2f\" y=\"%d\" width=\"%.2f\" height=\"%d\" rx=\"2\" fill=\"rgb(%d,%d,%d)\"/>",
        x, y, w > 1.0 ? w - 0.5 : w, frame_h - 1, cr, cg, cb);
      int max_chars = (int)((w - 6.0) / 7.2);
      fsh_buf_printf(&b, "<text x=\"%.2f\" y=\"%d\">", x + 3.0, y + 13);
      if (max_chars >= 3) {
        size_t nlen = strlen(rects[i].name);
        if ((int)nlen <= max_chars) {
          fsh_buf_xml(&b, rects[i].name);
        } else {
          char cut[128];
          int keep = max_chars - 2;
          if (keep > (int)sizeof cut - 4) keep = (int)sizeof cut - 4;
          if (keep < 1) keep = 1;
          while (keep > 0 && ((unsigned char)rects[i].name[keep] & 0xC0) == 0x80) keep--;
          memcpy(cut, rects[i].name, (size_t)keep);
          cut[keep] = '.';
          cut[keep + 1] = '.';
          cut[keep + 2] = 0;
          fsh_buf_xml(&b, cut);
        }
      }
      fsh_buf_puts(&b, "</text></g>\n");
    }
  }

  fsh_buf_printf(&b,
    "<script><![CDATA[\n"
    "(function(){\n"
    "var pad=%d,iw=%d,gs=document.getElementsByClassName('fg'),rst=document.getElementById('reset');\n"
    "function zoom(zx,zw){\n"
    "  rst.style.display=(zx>0||zw<1)?'block':'none';\n"
    "  for(var i=0;i<gs.length;i++){\n"
    "    var g=gs[i],x=parseFloat(g.getAttribute('data-x')),w=parseFloat(g.getAttribute('data-w'));\n"
    "    var x0=Math.max(x,zx),x1=Math.min(x+w,zx+zw);\n"
    "    if(x1<=x0){g.style.display='none';continue;}\n"
    "    g.style.display='';\n"
    "    var px=pad+((x0-zx)/zw)*iw,pw=((x1-x0)/zw)*iw;\n"
    "    var r=g.getElementsByTagName('rect')[0],t=g.getElementsByTagName('text')[0];\n"
    "    r.setAttribute('x',px.toFixed(2));r.setAttribute('width',Math.max(0.5,pw-0.5).toFixed(2));\n"
    "    t.setAttribute('x',(px+3).toFixed(2));\n"
    "  }\n"
    "}\n"
    "for(var i=0;i<gs.length;i++){gs[i].addEventListener('click',function(){zoom(parseFloat(this.getAttribute('data-x')),parseFloat(this.getAttribute('data-w')));});}\n"
    "rst.addEventListener('click',function(){zoom(0,1);});\n"
    "})();\n"
    "]]></script>\n</svg>\n", pad, inner_w);

  int ok = !b.failed && b.data != NULL && fwrite(b.data, 1, b.len, fp) == b.len;
  free(b.data);
  for (size_t i = 0; i < rcount; i++) free(rects[i].name);
  free(rects);
  return ok;
}

static int fsh_prof_is_folded(const char *path) {
  size_t len = strlen(path);
  return (len >= 7 && strcmp(path + len - 7, ".folded") == 0) ||
         (len >= 4 && strcmp(path + len - 4, ".txt") == 0);
}

__attribute__((constructor)) static void fsh_prof_init(void) {
  const char *out = getenv("FISH_PROFILE");
  if (out && (strcmp(out, "0") == 0 || strcmp(out, "off") == 0 || strcmp(out, "false") == 0)) return;
  if (out && out[0] && strcmp(out, "1") != 0 && strcmp(out, "true") != 0) {
    int n = snprintf(fsh_prof_out, sizeof fsh_prof_out, "%s", out);
    if (n < 0 || (size_t)n >= sizeof fsh_prof_out) {
      fprintf(stderr, "fish profile: FISH_PROFILE path is too long (max %zu bytes)\n", sizeof fsh_prof_out - 1);
      return;
    }
  }
  const char *hz_env = getenv("FISH_PROFILE_HZ");
  if (hz_env && hz_env[0]) {
    char *end = NULL;
    long v = strtol(hz_env, &end, 10);
    if (end && *end == '\0' && v >= 10 && v <= 10000) fsh_prof_hz = v;
  }
  fsh_prof_main_slot = -2;
  fsh_prof_main_slot = fsh_prof_register();
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fsh_prof_handler;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  if (sigaction(SIGPROF, &sa, NULL) != 0) {
    fsh_prof_unregister(fsh_prof_main_slot);
    fsh_prof_main_slot = -1;
    return;
  }
  __atomic_store_n(&fsh_prof_enabled, 1, __ATOMIC_SEQ_CST);
  if (pthread_create(&fsh_prof_thread, NULL, fsh_prof_sampler, NULL) != 0) {
    __atomic_store_n(&fsh_prof_enabled, 0, __ATOMIC_SEQ_CST);
    fsh_prof_unregister(fsh_prof_main_slot);
    fsh_prof_main_slot = -1;
    return;
  }
  __atomic_store_n(&fsh_prof_started, 1, __ATOMIC_RELEASE);
}

__attribute__((destructor)) static void fsh_prof_fini(void) {
  if (!__atomic_load_n(&fsh_prof_started, __ATOMIC_ACQUIRE)) return;
  __atomic_store_n(&fsh_prof_started, 0, __ATOMIC_RELEASE);
  pthread_mutex_lock(&fsh_prof_lock);
  fsh_prof_stopping = 1;
  pthread_cond_broadcast(&fsh_prof_cond);
  pthread_mutex_unlock(&fsh_prof_lock);
  pthread_join(fsh_prof_thread, NULL);
  __atomic_store_n(&fsh_prof_enabled, 0, __ATOMIC_SEQ_CST);
  for (int i = 0; i < 500 && __atomic_load_n(&fsh_prof_in_flight, __ATOMIC_SEQ_CST) > 0; i++) {
    struct timespec ts = { 0, 100000 };
    nanosleep(&ts, NULL);
  }
  signal(SIGPROF, SIG_IGN);
  fsh_prof_unregister(fsh_prof_main_slot);
  fsh_prof_drain();

  fsh_prof_entry *sorted = fsh_prof_count > 0 ? malloc(fsh_prof_count * sizeof(fsh_prof_entry)) : NULL;
  size_t n = 0;
  if (sorted) {
    for (size_t i = 0; i < fsh_prof_cap; i++) {
      if (fsh_prof_entries[i].stack) sorted[n++] = fsh_prof_entries[i];
    }
    if (n > 1) qsort(sorted, n, sizeof(fsh_prof_entry), fsh_prof_entry_cmp);
  }

  FILE *fp = fopen(fsh_prof_out, "wb");
  if (!fp) {
    fprintf(stderr, "fish profile: failed to write '%s' (%s)\n", fsh_prof_out, strerror(errno));
  } else {
    int ok = 1;
    if (fsh_prof_is_folded(fsh_prof_out)) {
      for (size_t i = 0; i < n; i++) {
        if (fprintf(fp, "%s %llu\n", sorted[i].stack, (unsigned long long)sorted[i].count) < 0) { ok = 0; break; }
      }
    } else {
      ok = fsh_prof_write_svg(fp, sorted, n, fsh_prof_total);
    }
    if (ferror(fp)) ok = 0;
    if (fclose(fp) != 0) ok = 0;
    if (!ok) {
      fprintf(stderr, "fish profile: failed to write '%s'\n", fsh_prof_out);
    } else {
      int64_t threads = __atomic_load_n(&fsh_prof_threads_seen, __ATOMIC_RELAXED);
      fprintf(stderr, "fish profile: %llu samples across %lld thread%s written to %s\n",
        (unsigned long long)fsh_prof_total, (long long)threads, threads == 1 ? "" : "s", fsh_prof_out);
    }
  }

  free(sorted);
  for (size_t i = 0; i < fsh_prof_cap; i++) free(fsh_prof_entries[i].stack);
  free(fsh_prof_entries);
  fsh_prof_entries = NULL;
  fsh_prof_cap = fsh_prof_count = 0;
}
#endif

// Single-threaded deterministic simulation executor: no worker, timer, reactor, or pool threads.
static int32_t fsh_sim_run(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, void *out, const char *name, const char *site) {
  fsh_sim_stopping = 0;
  fsh_main_task = fsh_rt_spawn(poll, drop, drop_output, frame, frame_size, output_size, name, site);
  for (int phase = 0; phase < 2; phase++) {
    if (phase == 1) {
      if (fsh_panicked || fsh_main_task->outcome == 2) break;
      fsh_timeouts_main_returned();
    }
    for (;;) {
      if (fsh_panicked) break;
      fsh_sim_tick();
      if (phase == 0 && __atomic_load_n(&fsh_main_task->state, __ATOMIC_ACQUIRE) == FSH_DONE) break;
      if (phase == 1) {
        int32_t claimed = __atomic_load_n(&fsh_timeouts_claimed, __ATOMIC_ACQUIRE);
        if (fsh_timeouts_task ? __atomic_load_n(&fsh_timeouts_task->state, __ATOMIC_ACQUIRE) == FSH_DONE : !claimed) break;
      }
      fsh_sim_fire_due();
      if (fsh_sim_ready_count > 0) {
        // On real time, tasks run in the order they woke, as a native worker's queue runs them.
        // ponytail: taking the first shifts the rest; a ring buffer if thousands wait at once.
        fsh_task *t;
        if (fsh_sim_real) {
          t = fsh_sim_ready[0];
          memmove(fsh_sim_ready, fsh_sim_ready + 1, (size_t)(--fsh_sim_ready_count) * sizeof *fsh_sim_ready);
        } else {
          int64_t idx = (int64_t)(fsh_sim_next_u64(fsh_sim_sched_rng) % (uint64_t)fsh_sim_ready_count);
          t = fsh_sim_ready[idx];
          fsh_sim_ready[idx] = fsh_sim_ready[--fsh_sim_ready_count];
        }
        fsh_run(t);
        continue;
      }
      int64_t next_ns = 0;
      if (fsh_sim_next_event_ns(&next_ns)) {
        // On real time nothing is due before the next timer, so the thread sleeps until it, in
        // WASI's poll_oneoff.
        if (fsh_sim_real && next_ns > fsh_sim_now_ns) {
          int64_t wait = next_ns - fsh_sim_now_ns;
          struct timespec for_ = { (time_t)(wait / 1000000000), (long)(wait % 1000000000) };
          nanosleep(&for_, NULL);
          fsh_sim_tick();
        }
        if (next_ns > fsh_sim_now_ns) fsh_sim_now_ns = next_ns;
        fsh_sim_fire_due();
        continue;
      }
      if (phase == 0 && __atomic_load_n(&fsh_main_task->state, __ATOMIC_ACQUIRE) == FSH_DONE) break;
      if (phase == 1) {
        int32_t claimed = __atomic_load_n(&fsh_timeouts_claimed, __ATOMIC_ACQUIRE);
        if (fsh_timeouts_task ? __atomic_load_n(&fsh_timeouts_task->state, __ATOMIC_ACQUIRE) == FSH_DONE : !claimed) break;
      }
      if (fsh_sim_real) fputs("fish: deadlock: every task waits, and no timer or network event can wake one\n", stderr);
      else fprintf(stderr, "fish sim deadlock (seed %llu) at %lldms: no runnable tasks, timers, or network events\n",
        (unsigned long long)fsh_sim_seed_val, (long long)(fsh_sim_now_ns / 1000000));
      for (int sh = 0; sh < FSH_ALIVE_SHARDS; sh++) for (fsh_task *a = fsh_alive[sh].head; a; a = a->next) {
        const char *aw = a->awaiting ? a->awaiting : "idle";
        fprintf(stderr, "  task #%lld (%s): awaiting %s\n", (long long)a->id, a->name && a->name[0] ? a->name : "<anonymous>", aw);
      }
      fflush(stderr);
      fsh_abandoned = 1;
      exit(101);
    }
  }
  fsh_sim_stopping = 1;
  fsh_sim_drain_events();
  while (fsh_timer_count > 0) fsh_timer_fire(fsh_timer_take(), 0);
  free(fsh_timers);
  fsh_timers = NULL;
  fsh_timer_capacity = 0;
  for (;;) {
    fsh_task *t = NULL;
    for (int sh = 0; sh < FSH_ALIVE_SHARDS && !t; sh++) t = fsh_alive[sh].head;
    if (!t) break;
    fsh_unlink(t);
    __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
    t->drop(t->memory);
    if (t->joiner) fsh_task_release(t->joiner);
    t->joiner = NULL;
    fsh_task_release(t);
  }
  while (fsh_timeout_count > 0) {
    fsh_timeout t = fsh_timeout_take(0);
    ((void (*)(void *))t.vtable[0])(t.block);
  }
  free(fsh_timeouts);
  fsh_timeouts = NULL;
  fsh_timeout_capacity = 0;
  fsh_index_free(&fsh_timeout_places);
  if (fsh_timeouts_waiter) fsh_task_release(fsh_timeouts_waiter);
  if (fsh_timeouts_task) fsh_task_release(fsh_timeouts_task);
  fsh_timeouts_waiter = fsh_timeouts_task = NULL;
  fsh_sim_free_globals();
  if (fsh_panicked) {
    fsh_task_release(fsh_main_task);
    exit(101);
  }
  int32_t outcome = fsh_main_task->outcome;
  memcpy(out, fsh_output(fsh_main_task), output_size);
  fsh_main_task->outcome = 0;
  fsh_task_release(fsh_main_task);
  return outcome;
}

// The runtime started with no main task, for a library whose host calls in from its own threads:
// the workers, the reactor and the timer thread, once, left running until the process ends.
// ponytail: a panicking task here prints its message but nothing waits to end the process with
// 101, as a program's main thread does; give libraries a panic hook if that matters.
static pthread_once_t fsh_background_once = PTHREAD_ONCE_INIT;

// One worker per core, or as many as FISH_WORKERS gives, for a container whose CPU quota is below
// its cores. As Tokio treats TOKIO_WORKER_THREADS, anything but a positive whole number ends the
// program at start rather than running with a guess.
static int64_t fsh_worker_count(void) {
  const char *given = getenv("FISH_WORKERS");
  if (!given) {
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    return cores > 0 ? cores : 1;
  }
  char *end = NULL;
  errno = 0;
  long long n = strtoll(given, &end, 10);
  if (*given < '0' || *given > '9' || *end != '\0' || errno != 0 || n < 1) {
    fflush(NULL);
    fprintf(stderr, "FISH_WORKERS must be a whole number of worker threads, at least 1, not '%s'\n", given);
    exit(101);
  }
  return (int64_t)n;
}
static void fsh_background_start(void) {
  fsh_workers = fsh_worker_count();
  fsh_queue *queues = calloc(fsh_workers, sizeof(fsh_queue));
  fsh_threads = calloc(fsh_workers, sizeof(pthread_t));
  fsh_queues = queues;
  fsh_io_start();
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 64 << 20);
  for (int64_t i = 0; i < fsh_workers; i++) {
    pthread_create(&fsh_threads[i], &attr, fsh_work, (void *)i);
    pthread_detach(fsh_threads[i]);
  }
  pthread_attr_destroy(&attr);
  pthread_create(&fsh_timer_thread, NULL, fsh_timing, NULL);
  pthread_detach(fsh_timer_thread);
}
static void fsh_rt_start_background(void) {
  pthread_once(&fsh_background_once, fsh_background_start);
}

// Runs an async main: starts the workers, runs main as the first task until it is done or a
// task panics, stops them, drops every task still alive, and gives main's outcome, its poll
// result copied to out.
int32_t fsh_rt_run(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, void *out, const char *name, const char *site) {
  fsh_sim_init();
  if (fsh_sim_active) return fsh_sim_run(poll, drop, drop_output, frame, frame_size, output_size, out, name, site);
  fsh_workers = fsh_worker_count();
  fsh_queues = calloc(fsh_workers, sizeof(fsh_queue));
  fsh_threads = calloc(fsh_workers, sizeof(pthread_t));
  fsh_main_task = fsh_rt_spawn(poll, drop, drop_output, frame, frame_size, output_size, name, site);
  // The reactor is ready before any task can wait on a socket.
  fsh_io_start();
  fsh_inspector_start();
  // Workers get 64 MiB stacks, since main's calls run on them: deep recursion, as a compiler's
  // over a program's tree, goes as far as it does under a JavaScript engine. Only the pages a
  // thread touches are ever committed.
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 64 << 20);
  for (int64_t i = 0; i < fsh_workers; i++) pthread_create(&fsh_threads[i], &attr, fsh_work, (void *)i);
  pthread_attr_destroy(&attr);
  pthread_create(&fsh_timer_thread, NULL, fsh_timing, NULL);
  pthread_mutex_lock(&fsh_alive_lock);
  while (__atomic_load_n(&fsh_main_task->state, __ATOMIC_ACQUIRE) != FSH_DONE && !fsh_panicked) pthread_cond_wait(&fsh_finished, &fsh_alive_lock);
  pthread_mutex_unlock(&fsh_alive_lock);
  // Pending timers keep the program alive: the timer task runs them, then ends. A
  // main that failed ends the program with its error, its timers dropped with the other tasks;
  // a timer task claimed but not yet registered is waited for.
  if (fsh_main_task->outcome != 2) {
    fsh_timeouts_main_returned();
    pthread_mutex_lock(&fsh_alive_lock);
    while (!fsh_panicked) {
      int32_t claimed = __atomic_load_n(&fsh_timeouts_claimed, __ATOMIC_ACQUIRE);
      if (fsh_timeouts_task ? __atomic_load_n(&fsh_timeouts_task->state, __ATOMIC_ACQUIRE) == FSH_DONE : !claimed) break;
      pthread_cond_wait(&fsh_finished, &fsh_alive_lock);
    }
    pthread_mutex_unlock(&fsh_alive_lock);
  }
  pthread_mutex_lock(&fsh_park);
  __atomic_store_n(&fsh_stopping, 1, __ATOMIC_SEQ_CST);
  pthread_cond_broadcast(&fsh_parked);
  // A worker stops between polls, so one inside a long poll with no await can't be waited for:
  // past a grace period, its task and every other is abandoned rather than dropped.
  struct timespec until;
  clock_gettime(CLOCK_REALTIME, &until);
  until.tv_nsec += 100000000;
  until.tv_sec += until.tv_nsec / 1000000000;
  until.tv_nsec %= 1000000000;
  while ((fsh_stopped < fsh_workers || __atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0 || __atomic_load_n(&fsh_shutdown_busy, __ATOMIC_SEQ_CST) != 0) && pthread_cond_timedwait(&fsh_left, &fsh_park, &until) == 0) {}
  // A blocking task or pool job still active (or a shutdown signal still aborting) can't be dropped
  // while its thread may still touch runtime state.
  int stuck = fsh_stopped < fsh_workers || __atomic_load_n(&fsh_blocking_live, __ATOMIC_ACQUIRE) != 0 || __atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0 || __atomic_load_n(&fsh_shutdown_busy, __ATOMIC_SEQ_CST) != 0;
  pthread_mutex_unlock(&fsh_park);
  if (stuck) {
    fsh_abandoned = 1;
    // Detached, the abandoned threads end with the process rather than as leaks a thread
    // sanitizer reports.
    for (int64_t i = 0; i < fsh_workers; i++) pthread_detach(fsh_threads[i]);
    pthread_detach(fsh_timer_thread);
    pthread_detach(fsh_io_thread);
    fsh_inspector_stop(1);
    if (fsh_panicked) exit(101);
    memcpy(out, fsh_output(fsh_main_task), output_size);
    return fsh_main_task->outcome;
  }
  for (int64_t i = 0; i < fsh_workers; i++) pthread_join(fsh_threads[i], NULL);
  // A pool thread is never joined, so one still freeing a task it finished is waited for here.
  while (__atomic_load_n(&fsh_blocking_ending, __ATOMIC_ACQUIRE) != 0) sched_yield();
  pthread_mutex_lock(&fsh_timer_lock);
  fsh_timers_stopping = 1;
  pthread_cond_signal(&fsh_timer_changed);
  pthread_mutex_unlock(&fsh_timer_lock);
  pthread_join(fsh_timer_thread, NULL);
  fsh_io_stop();
  fsh_inspector_stop(0);
  while (fsh_timer_count > 0) fsh_timer_fire(fsh_timer_take(), 0);
  free(fsh_timers);
  if (fsh_shutdown_end) {
    fsh_shutdown_end();
    fsh_shutdown_end = NULL;
  }
  // Every task not done is dropped where it stopped; one dropping may release another.
  for (;;) {
    fsh_task *t = NULL;
    for (int sh = 0; sh < FSH_ALIVE_SHARDS && !t; sh++) {
      pthread_mutex_lock(&fsh_alive[sh].lock);
      t = fsh_alive[sh].head;
      if (t) {
        fsh_unlink(t);
        __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
      }
      pthread_mutex_unlock(&fsh_alive[sh].lock);
    }
    if (!t) break;
    t->drop(t->memory);
    if (t->joiner) fsh_task_release(t->joiner);
    t->joiner = NULL;
    fsh_task_release(t);
  }
  // Timers left, set after the timer task ended or left by a failed main, are dropped.
  while (fsh_timeout_count > 0) {
    fsh_timeout t = fsh_timeout_take(0);
    ((void (*)(void *))t.vtable[0])(t.block);
  }
  free(fsh_timeouts);
  fsh_timeouts = NULL;
  fsh_timeout_capacity = 0;
  fsh_index_free(&fsh_timeout_places);
  if (fsh_timeouts_waiter) fsh_task_release(fsh_timeouts_waiter);
  if (fsh_timeouts_task) fsh_task_release(fsh_timeouts_task);
  fsh_timeouts_waiter = fsh_timeouts_task = NULL;
  for (int64_t i = 0; i < fsh_workers; i++) free(fsh_queues[i].ring);
  fsh_queue_lock(&fsh_injected);
  free(fsh_injected.ring);
  fsh_injected.ring = NULL;
  fsh_injected.head = fsh_injected.count = fsh_injected.capacity = 0;
  fsh_queue_unlock(&fsh_injected);
  free(fsh_queues);
  free(fsh_threads);
  if (fsh_panicked) {
    fsh_task_release(fsh_main_task);
    exit(101);
  }
  int32_t outcome = fsh_main_task->outcome;
  memcpy(out, fsh_output(fsh_main_task), output_size);
  fsh_main_task->outcome = 0;
  fsh_task_release(fsh_main_task);
  return outcome;
}

// Regexes: programs compiled while compiling (src/regex.fsh), run over a string's UTF-16 code
// units. A pattern without backreferences or lookaround runs on a Pike VM, linear in the input;
// one with them on a backtracking VM over the same program.

enum { RX_MATCH, RX_CHAR, RX_ANY, RX_ANY_ALL, RX_SET, RX_SPLIT, RX_JUMP, RX_SAVE, RX_ASSERT, RX_RESET, RX_MARK, RX_CHECK, RX_BACKREF, RX_LOOK, RX_LOOK_END };
#define RX_BACKWARD 32
#define RX_HEADER 4

typedef struct {
  const int32_t *code;
  const uint16_t *in;
  int64_t n;
  int unicode;
  int32_t slots;
  struct fsh_rx_scratch *scratch;
} fsh_rx;

static int fsh_rx_line(uint32_t c) { return c == '\n' || c == '\r' || c == 0x2028 || c == 0x2029; }

// The character at pos, and its width in units: a surrogate pair is one under 'u'.
static uint32_t fsh_rx_at(const fsh_rx *r, int64_t pos, int64_t *width) {
  uint32_t c = r->in[pos];
  *width = 1;
  if (r->unicode && c >= 0xD800 && c <= 0xDBFF && pos + 1 < r->n && r->in[pos + 1] >= 0xDC00 && r->in[pos + 1] <= 0xDFFF) {
    *width = 2;
    return 0x10000 + ((c - 0xD800) << 10) + (r->in[pos + 1] - 0xDC00);
  }
  return c;
}

// The character ending at pos, read backwards inside a lookbehind.
static uint32_t fsh_rx_before(const fsh_rx *r, int64_t pos, int64_t *width) {
  uint32_t c = r->in[pos - 1];
  *width = 1;
  if (r->unicode && c >= 0xDC00 && c <= 0xDFFF && pos >= 2 && r->in[pos - 2] >= 0xD800 && r->in[pos - 2] <= 0xDBFF) {
    *width = 2;
    return 0x10000 + ((r->in[pos - 2] - 0xD800) << 10) + (c - 0xDC00);
  }
  return c;
}

static int fsh_rx_in_set(const int32_t *ranges, int32_t count, uint32_t c) {
  int32_t lo = 0, hi = count - 1;
  while (lo <= hi) {
    int32_t mid = (lo + hi) / 2;
    if (c < (uint32_t)ranges[mid * 2]) hi = mid - 1;
    else if (c > (uint32_t)ranges[mid * 2 + 1]) lo = mid + 1;
    else return 1;
  }
  return 0;
}

static int fsh_rx_word(const fsh_rx *r, int64_t pos, int folds) {
  if (pos < 0 || pos >= r->n) return 0;
  uint32_t c = r->in[pos];
  return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_' || (folds && (c == 0x17F || c == 0x212A));
}

static int fsh_rx_assert(const fsh_rx *r, const int32_t *op, int64_t pos) {
  switch (op[1]) {
    case 0: return pos == 0 || (op[2] && fsh_rx_line(r->in[pos - 1]));
    case 1: return pos == r->n || (op[2] && fsh_rx_line(r->in[pos]));
    case 2: return fsh_rx_word(r, pos - 1, op[3]) != fsh_rx_word(r, pos, op[3]);
    default: return fsh_rx_word(r, pos - 1, op[3]) == fsh_rx_word(r, pos, op[3]);
  }
}

// How many words an instruction takes.
static int32_t fsh_rx_size(const int32_t *op) {
  switch (op[0] & ~RX_BACKWARD) {
    case RX_MATCH: case RX_ANY: case RX_ANY_ALL: case RX_LOOK_END: return 1;
    case RX_CHAR: case RX_JUMP: case RX_SAVE: case RX_MARK: case RX_CHECK: return 2;
    case RX_SPLIT: case RX_RESET: case RX_LOOK: return 3;
    case RX_ASSERT: return 4;
    case RX_SET: return 2 + op[1] * 2;
    default: return 3 + op[2];
  }
}

// Whether a one-character instruction takes c.
static int fsh_rx_takes(const int32_t *op, uint32_t c) {
  switch (op[0] & ~RX_BACKWARD) {
    case RX_CHAR: return c == (uint32_t)op[1];
    case RX_ANY: return !fsh_rx_line(c);
    case RX_ANY_ALL: return 1;
    default: return fsh_rx_in_set(op + 2, op[1], c);
  }
}

// The Pike VM: every thread steps over a character together, in priority order, so the first
// to match beats those after it, as a backtracking matcher would find it first.
typedef struct {
  int32_t count;
  int32_t *pcs;
  int64_t *slots;
  int64_t stamp;
} fsh_rx_list;

// Follows the steps that take no character from pc, in priority order, putting each thread that
// reaches one that does on the list. A slot a step sets is put back once what follows it is
// explored, by a frame below it on the work stack, so nothing recurses on the C stack.
typedef struct {
  int32_t pc;
  int32_t slot;
  int64_t old;
} fsh_rx_work;

static void fsh_rx_add(fsh_rx *r, fsh_rx_list *l, int64_t *marks, int32_t start, int64_t pos, int64_t *slots, fsh_rx_work *work) {
  int64_t top = 0;
  work[top++] = (fsh_rx_work){start, -1, 0};
  while (top > 0) {
    fsh_rx_work w = work[--top];
    if (w.slot >= 0) {
      slots[w.slot] = w.old;
      continue;
    }
    int32_t pc = w.pc;
    if (marks[pc] == l->stamp) continue;
    marks[pc] = l->stamp;
    const int32_t *op = r->code + pc;
    switch (op[0]) {
      case RX_JUMP:
        work[top++] = (fsh_rx_work){op[1], -1, 0};
        break;
      case RX_SPLIT:
        work[top++] = (fsh_rx_work){op[2], -1, 0};
        work[top++] = (fsh_rx_work){op[1], -1, 0};
        break;
      case RX_SAVE:
      case RX_MARK: {
        int32_t k = op[0] == RX_SAVE ? op[1] : r->code[0] * 2 + op[1];
        work[top++] = (fsh_rx_work){0, k, slots[k]};
        slots[k] = pos;
        work[top++] = (fsh_rx_work){pc + 2, -1, 0};
        break;
      }
      case RX_CHECK:
        if (slots[r->code[0] * 2 + op[1]] != pos) work[top++] = (fsh_rx_work){pc + 2, -1, 0};
        break;
      case RX_RESET:
        for (int32_t k = op[1] * 2; k < op[2] * 2; k++) {
          work[top++] = (fsh_rx_work){0, k, slots[k]};
          slots[k] = -1;
        }
        work[top++] = (fsh_rx_work){pc + 3, -1, 0};
        break;
      case RX_ASSERT:
        if (fsh_rx_assert(r, op, pos)) work[top++] = (fsh_rx_work){pc + 4, -1, 0};
        break;
      default:
        l->pcs[l->count] = pc;
        memcpy(l->slots + (int64_t)l->count * r->slots, slots, r->slots * sizeof(int64_t));
        l->count++;
    }
  }
}

// The Pike VM's buffers, made at a string's first search and kept for the searches after it.
// Marks are stamped by list, and stamps keep counting across searches, so none is cleared.
typedef struct fsh_rx_scratch {
  fsh_rx_work *work;
  int64_t *marks;
  int64_t stamp;
  int32_t *pcs[2];
  int64_t *slots[2];
  int64_t *start;
} fsh_rx_scratch;

static fsh_rx_scratch *fsh_rx_scratch_of(fsh_rx *r) {
  if (r->scratch) return r->scratch;
  // Each instruction is at most one thread in a list, and is followed at most once per list,
  // so the work stack holds at most what every instruction pushes.
  int32_t size = r->code[3], count = 0;
  int64_t room = 1;
  for (int32_t pc = RX_HEADER; pc < size; pc += fsh_rx_size(r->code + pc)) {
    const int32_t *op = r->code + pc;
    room += op[0] == RX_RESET ? (op[2] - op[1]) * 2 + 1 : 2;
    count++;
  }
  fsh_rx_scratch *sc = fsh_rt_alloc(sizeof(fsh_rx_scratch));
  sc->work = fsh_rt_alloc(room * sizeof(fsh_rx_work));
  sc->marks = fsh_rt_alloc(size * sizeof(int64_t));
  for (int32_t k = 0; k < size; k++) sc->marks[k] = -1;
  sc->stamp = 0;
  for (int k = 0; k < 2; k++) {
    sc->pcs[k] = fsh_rt_alloc(count * sizeof(int32_t));
    sc->slots[k] = fsh_rt_alloc((int64_t)count * r->slots * sizeof(int64_t));
  }
  sc->start = fsh_rt_alloc(r->slots * sizeof(int64_t));
  r->scratch = sc;
  return sc;
}

// From the index from, or only at it when anchored, as a sticky regex is.
static int fsh_rx_pike(fsh_rx *r, int64_t from, int anchored, int64_t *out) {
  fsh_rx_scratch *sc = fsh_rx_scratch_of(r);
  fsh_rx_work *work = sc->work;
  int64_t *marks = sc->marks, *start = sc->start;
  fsh_rx_list lists[2];
  for (int k = 0; k < 2; k++) {
    lists[k].count = 0;
    lists[k].pcs = sc->pcs[k];
    lists[k].slots = sc->slots[k];
  }
  int sticky = anchored, matched = 0;
  int64_t stamp = sc->stamp;
  fsh_rx_list *now = &lists[0], *next = &lists[1];
  now->stamp = stamp++;
  for (int64_t pos = from;;) {
    if (!matched && (pos == from || !sticky)) {
      for (int32_t k = 0; k < r->slots; k++) start[k] = -1;
      fsh_rx_add(r, now, marks, RX_HEADER, pos, start, work);
    }
    if (now->count == 0 && (matched || sticky || pos >= r->n)) break;
    int64_t width = 1;
    uint32_t c = pos < r->n ? fsh_rx_at(r, pos, &width) : 0;
    next->count = 0;
    next->stamp = stamp++;
    for (int32_t t = 0; t < now->count; t++) {
      int32_t pc = now->pcs[t];
      int64_t *slots = now->slots + (int64_t)t * r->slots;
      const int32_t *op = r->code + pc;
      if (op[0] == RX_MATCH) {
        matched = 1;
        memcpy(out, slots, r->code[0] * 2 * sizeof(int64_t));
        break;
      }
      if (pos < r->n && fsh_rx_takes(op, c)) fsh_rx_add(r, next, marks, pc + fsh_rx_size(op), pos + width, slots, work);
    }
    fsh_rx_list *swap = now;
    now = next;
    next = swap;
    if (pos >= r->n) break;
    pos += width;
  }
  sc->stamp = stamp;
  return matched;
}

// The backtracking VM, for backreferences and lookaround: choices and the slots each step
// changed go on one stack, so failing undoes them in order.
// A frame with pc -1 restores slot to pos when popped; any other is a choice to resume.
typedef struct {
  int64_t pc;
  int64_t pos;
  int64_t slot;
} fsh_rx_frame;

typedef struct {
  fsh_rx_frame *at;
  int64_t count, room;
} fsh_rx_stack;

static void fsh_rx_push(fsh_rx_stack *s, int64_t pc, int64_t pos, int64_t slot) {
  if (s->count == s->room) {
    s->room = s->room ? s->room * 2 : 64;
    fsh_rx_frame *grown = fsh_rt_alloc(s->room * sizeof(fsh_rx_frame));
    if (s->at) memcpy(grown, s->at, s->count * sizeof(fsh_rx_frame));
    fsh_rt_free(s->at);
    s->at = grown;
  }
  s->at[s->count++] = (fsh_rx_frame){pc, pos, slot};
}

// What a character folds to, for a backreference that ignores case: its pair in the table the
// program carries, or itself.
static int64_t fsh_rx_fold(const int32_t *table, int64_t c) {
  if (!table) return c;
  int32_t lo = 0, hi = table[0] - 1;
  while (lo <= hi) {
    int32_t mid = (lo + hi) / 2;
    if (c < table[1 + mid * 2]) hi = mid - 1;
    else if (c > table[1 + mid * 2]) lo = mid + 1;
    else return table[2 + mid * 2];
  }
  return c;
}

// Runs from pc at pos until a MATCH or LOOK_END, which gives 1, or until every choice made
// since floor fails, which gives 0 with the slots as they were.
static int fsh_rx_run(fsh_rx *r, fsh_rx_stack *s, int64_t *slots, int64_t pc, int64_t pos, int64_t *end) {
  int64_t floor = s->count;
  const int32_t *table = r->code[2] & 8 ? r->code + r->code[3] : NULL;
  for (;;) {
    const int32_t *op = r->code + pc;
    int back = op[0] & RX_BACKWARD;
    int fails = 0;
    switch (op[0] & ~RX_BACKWARD) {
      case RX_MATCH:
      case RX_LOOK_END:
        *end = pos;
        return 1;
      case RX_CHAR: case RX_ANY: case RX_ANY_ALL: case RX_SET: {
        int64_t width;
        if (back ? pos <= 0 : pos >= r->n) fails = 1;
        else {
          uint32_t c = back ? fsh_rx_before(r, pos, &width) : fsh_rx_at(r, pos, &width);
          if (fsh_rx_takes(op, c)) {
            pos += back ? -width : width;
            pc += fsh_rx_size(op);
          } else fails = 1;
        }
        break;
      }
      case RX_JUMP:
        pc = op[1];
        break;
      case RX_SPLIT:
        fsh_rx_push(s, op[2], pos, 0);
        pc = op[1];
        break;
      case RX_SAVE:
      case RX_MARK: {
        int32_t k = (op[0] & ~RX_BACKWARD) == RX_SAVE ? op[1] : r->code[0] * 2 + op[1];
        fsh_rx_push(s, -1, slots[k], k);
        slots[k] = pos;
        pc += 2;
        break;
      }
      case RX_CHECK:
        if (slots[r->code[0] * 2 + op[1]] == pos) fails = 1;
        else pc += 2;
        break;
      case RX_RESET:
        for (int32_t k = op[1] * 2; k < op[2] * 2; k++) {
          fsh_rx_push(s, -1, slots[k], k);
          slots[k] = -1;
        }
        pc += 3;
        break;
      case RX_ASSERT:
        if (fsh_rx_assert(r, op, pos)) pc += 4;
        else fails = 1;
        break;
      case RX_BACKREF: {
        // Every group of a name is tried in turn; the one that took part is matched again.
        int64_t from = -1, to = -1;
        for (int32_t g = 0; g < op[2]; g++) {
          if (slots[op[3 + g] * 2] >= 0 && slots[op[3 + g] * 2 + 1] >= 0) {
            from = slots[op[3 + g] * 2];
            to = slots[op[3 + g] * 2 + 1];
          }
        }
        int64_t length = from < 0 ? 0 : to - from;
        if (back ? pos - length < 0 : pos + length > r->n) {
          fails = 1;
          break;
        }
        int64_t at = back ? pos - length : pos;
        // Ignoring case under 'u', characters are compared whole, a surrogate pair as one.
        for (int64_t k = 0; k < length && !fails;) {
          int64_t wa = 1, wb = 1;
          uint32_t a = r->in[from + k], b = r->in[at + k];
          if (op[1] && r->unicode) {
            a = fsh_rx_at(r, from + k, &wa);
            b = fsh_rx_at(r, at + k, &wb);
          }
          if (wa != wb || (a != b && !(op[1] && fsh_rx_fold(table, a) == fsh_rx_fold(table, b)))) fails = 1;
          k += wa;
        }
        if (!fails) {
          pos = back ? pos - length : pos + length;
          pc += fsh_rx_size(op);
        }
        break;
      }
      case RX_LOOK: {
        // A lookaround matches its body where it stands, and keeps no choice from inside it.
        int64_t mark = s->count, ignored;
        int ok = fsh_rx_run(r, s, slots, pc + 3, pos, &ignored);
        if (op[1]) {
          // A negative one undoes what its body set.
          while (s->count > mark) {
            fsh_rx_frame f = s->at[--s->count];
            if (f.pc == -1) slots[f.slot] = f.pos;
          }
          ok = !ok;
        } else if (ok) {
          int64_t kept = mark;
          for (int64_t k = mark; k < s->count; k++) if (s->at[k].pc == -1) s->at[kept++] = s->at[k];
          s->count = kept;
        }
        if (ok) pc = op[2];
        else fails = 1;
        break;
      }
    }
    if (!fails) continue;
    // Undo back to the last choice since floor, and take it; with none, this run fails.
    for (;;) {
      if (s->count == floor) return 0;
      fsh_rx_frame f = s->at[--s->count];
      if (f.pc == -1) slots[f.slot] = f.pos;
      else {
        pc = f.pc;
        pos = f.pos;
        break;
      }
    }
  }
}

static int fsh_rx_backtrack(fsh_rx *r, int64_t from, int anchored, int64_t *out) {
  int64_t *slots = fsh_rt_alloc(r->slots * sizeof(int64_t));
  fsh_rx_stack s = {NULL, 0, 0};
  int matched = 0, sticky = anchored;
  for (int64_t start = from; start <= r->n && !matched; ) {
    for (int32_t k = 0; k < r->slots; k++) slots[k] = -1;
    int64_t end;
    matched = fsh_rx_run(r, &s, slots, RX_HEADER, start, &end);
    s.count = 0;
    if (sticky || start >= r->n) break;
    int64_t width = 1;
    fsh_rx_at(r, start, &width);
    start += width;
  }
  if (matched) memcpy(out, slots, r->code[0] * 2 * sizeof(int64_t));
  fsh_rt_free(s.at);
  fsh_rt_free(slots);
  return matched;
}

// A string's UTF-16 code units, which matching and match positions count in.
static uint16_t *fsh_rx_units(fsh_str *s, int64_t *count) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, k = 0;
  uint16_t *out = fsh_rt_alloc((n + 1) * sizeof(uint16_t));
  for (int64_t i = 0; i < n;) {
    uint32_t c = p[i];
    int w = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (w == 2) c = ((c & 0x1F) << 6) | (p[i + 1] & 0x3F);
    else if (w == 3) c = ((c & 0x0F) << 12) | ((p[i + 1] & 0x3F) << 6) | (p[i + 2] & 0x3F);
    else if (w == 4) c = ((c & 0x07) << 18) | ((p[i + 1] & 0x3F) << 12) | ((p[i + 2] & 0x3F) << 6) | (p[i + 3] & 0x3F);
    i += w;
    if (c >= 0x10000) {
      c -= 0x10000;
      out[k++] = 0xD800 + (c >> 10);
      out[k++] = 0xDC00 + (c & 0x3FF);
    } else out[k++] = c;
  }
  *count = k;
  return out;
}

static void fsh_rx_open(fsh_rx *r, const int32_t *code, fsh_str *s) {
  r->code = code;
  r->unicode = code[2] & 1;
  r->slots = code[0] * 2 + code[1];
  r->in = fsh_rx_units(s, &r->n);
  r->scratch = NULL;
}

static void fsh_rx_close(fsh_rx *r) {
  fsh_rx_scratch *sc = r->scratch;
  if (sc) {
    for (int k = 0; k < 2; k++) {
      fsh_rt_free(sc->pcs[k]);
      fsh_rt_free(sc->slots[k]);
    }
    fsh_rt_free(sc->start);
    fsh_rt_free(sc->marks);
    fsh_rt_free(sc->work);
    fsh_rt_free(sc);
  }
  fsh_rt_free((void *)r->in);
}

static int fsh_rx_find(fsh_rx *r, int64_t from, int anchored, int64_t *out) {
  return r->code[2] & 4 ? fsh_rx_backtrack(r, from, anchored, out) : fsh_rx_pike(r, from, anchored, out);
}

// Matches a regex against s, writing each group's start and end, in code units or -1, to out,
// which holds two words per group, the whole match first.
// Matching starts at code unit 'from', as JavaScript's does at lastIndex: a position below 0
// counts as 0, and one past the end matches nothing.
int fsh_rt_regex_match_at(const int32_t *code, fsh_str *s, int64_t from, int64_t *out) {
  fsh_rx r;
  fsh_rx_open(&r, code, s);
  if (from < 0) from = 0;
  int matched = from <= r.n && fsh_rx_find(&r, from, code[2] & 2, out);
  fsh_rx_close(&r);
  return matched;
}

int fsh_rt_regex_match(const int32_t *code, fsh_str *s, int64_t *out) {
  return fsh_rt_regex_match_at(code, s, 0, out);
}

int fsh_rt_regex_test_at(const int32_t *code, fsh_str *s, int64_t from) {
  int64_t *out = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  int matched = fsh_rt_regex_match_at(code, s, from, out);
  fsh_rt_free(out);
  return matched;
}

int fsh_rt_regex_test(const int32_t *code, fsh_str *s) {
  return fsh_rt_regex_test_at(code, s, 0);
}

// Where the next search goes after an empty match at i: one character on, a surrogate pair
// whole under 'u', as AdvanceStringIndex says.
static int64_t fsh_rx_advance(const fsh_rx *r, int64_t i) {
  if (i >= r->n) return i + 1;
  int64_t width = 1;
  fsh_rx_at(r, i, &width);
  return i + width;
}

// The matches of a regex in one string, the first or with 'g' each in turn, and a string
// built from the text between them and what replaces each.
typedef struct {
  fsh_rx r;
  fsh_str *s;
  int64_t *out;
  int64_t at, last;
  int global, done;
  char *built;
  int64_t length, room;
} fsh_rx_iter;

fsh_rx_iter *fsh_rt_regex_iter(const int32_t *code, fsh_str *s, int32_t global) {
  fsh_rx_iter *it = fsh_rt_alloc(sizeof(fsh_rx_iter));
  fsh_rx_open(&it->r, code, s);
  it->s = s;
  it->out = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  it->at = it->last = 0;
  it->global = global < 0 ? (code[2] & 32) != 0 : global;
  it->done = 0;
  it->built = NULL;
  it->length = it->room = 0;
  return it;
}

int fsh_rt_regex_next(fsh_rx_iter *it) {
  if (it->done || it->at > it->r.n || !fsh_rx_find(&it->r, it->at, it->r.code[2] & 2, it->out)) {
    it->done = 1;
    return 0;
  }
  it->at = it->out[1] == it->out[0] ? fsh_rx_advance(&it->r, it->out[1]) : it->out[1];
  if (!it->global) it->done = 1;
  return 1;
}

int64_t *fsh_rt_regex_slots(fsh_rx_iter *it) { return it->out; }

// The text a group took, or null when it took none.
fsh_str *fsh_rt_regex_capture(fsh_rx_iter *it, int64_t group) {
  int64_t from = it->out[group * 2], to = it->out[group * 2 + 1];
  return from < 0 ? NULL : fsh_rt_str_slice(it->s, from, to, 1);
}

static void fsh_rx_append(fsh_rx_iter *it, const char *bytes, int64_t n) {
  if (it->length + n > it->room) {
    int64_t room = (it->length + n) * 2 + 16;
    char *grown = fsh_rt_alloc(room);
    if (it->built) memcpy(grown, it->built, it->length);
    fsh_rt_free(it->built);
    it->built = grown;
    it->room = room;
  }
  memcpy(it->built + it->length, bytes, n);
  it->length += n;
}

static void fsh_rx_append_str(fsh_rx_iter *it, fsh_str *s) {
  FSH_OPEN(s);
  if (s) fsh_rx_append(it, s->bytes, s->length);
}

// The units from..to of the string matched, appended as WTF-8.
static void fsh_rx_append_units(fsh_rx_iter *it, int64_t from, int64_t to) {
  if (from >= to) return;
  fsh_str *part = fsh_rt_str_slice(it->s, from, to, 1);
  fsh_rx_append_str(it, part);
  fsh_rt_str_release(part);
}

// Before a match's replacement goes the text since the last one.
void fsh_rt_regex_put(fsh_rx_iter *it, fsh_str *replacement) {
  fsh_rx_append_units(it, it->last, it->out[0]);
  fsh_rx_append_str(it, replacement);
  it->last = it->out[1];
}

// A group's number for $<name>, from the names the program lists after its instructions.
static int64_t fsh_rx_named(const fsh_rx_iter *it, const unsigned char *name, int64_t n) {
  const int32_t *code = it->r.code;
  if (!(code[2] & 16)) return -1;
  const int32_t *p = code + code[3] + (code[2] & 8 ? 1 + code[code[3]] * 2 : 0);
  int64_t found = -1;
  for (int32_t k = 0, count = *p++; k < count; k++) {
    int32_t group = *p++, length = *p++;
    int same = length == n;
    for (int32_t j = 0; j < length; j++) same = same && p[j] == name[j];
    p += length;
    // Of a name's groups, the one that took part.
    if (same && (found < 0 || it->out[group * 2] >= 0)) found = group;
  }
  return found;
}

// A replacement string's patterns, as String.prototype.replace reads them: $$, $&, the text
// before and after the match,
// $n and $nn for an existing group, and $<name> when the pattern names groups.
void fsh_rt_regex_put_pattern(fsh_rx_iter *it, fsh_str *pattern) {
  FSH_OPEN(pattern);
  fsh_rx_append_units(it, it->last, it->out[0]);
  const unsigned char *p = pattern ? (const unsigned char *)pattern->bytes : NULL;
  int64_t n = pattern ? pattern->length : 0, groups = it->r.code[0] - 1;
  for (int64_t i = 0; i < n; i++) {
    if (p[i] != '$' || i + 1 >= n) {
      fsh_rx_append(it, (const char *)p + i, 1);
      continue;
    }
    unsigned char c = p[i + 1];
    if (c == '$') fsh_rx_append(it, "$", 1), i++;
    else if (c == '&') fsh_rx_append_units(it, it->out[0], it->out[1]), i++;
    else if (c == 0x60) fsh_rx_append_units(it, 0, it->out[0]), i++;
    else if (c == '\'') fsh_rx_append_units(it, it->out[1], it->r.n), i++;
    else if (c >= '0' && c <= '9') {
      int64_t one = c - '0', two = i + 2 < n && p[i + 2] >= '0' && p[i + 2] <= '9' ? one * 10 + (p[i + 2] - '0') : -1;
      int64_t g = two >= 1 && two <= groups ? two : one >= 1 && one <= groups ? one : -1;
      if (g < 0) {
        fsh_rx_append(it, "$", 1);
        continue;
      }
      if (it->out[g * 2] >= 0) fsh_rx_append_units(it, it->out[g * 2], it->out[g * 2 + 1]);
      i += g == two ? 2 : 1;
    } else if (c == '<' && (it->r.code[2] & 16)) {
      int64_t close = i + 2;
      while (close < n && p[close] != '>') close++;
      if (close >= n) {
        fsh_rx_append(it, "$", 1);
        continue;
      }
      int64_t g = fsh_rx_named(it, p + i + 2, close - i - 2);
      if (g >= 0 && it->out[g * 2] >= 0) fsh_rx_append_units(it, it->out[g * 2], it->out[g * 2 + 1]);
      i = close;
    } else fsh_rx_append(it, "$", 1);
  }
  it->last = it->out[1];
}

// The string built: what was put, then the rest of the string matched.
fsh_str *fsh_rt_regex_finish(fsh_rx_iter *it) {
  fsh_rx_append_units(it, it->last, it->r.n);
  fsh_str *made = fsh_str_of(it->built ? it->built : "", it->length);
  fsh_rt_free(it->built);
  fsh_rt_free(it->out);
  fsh_rx_close(&it->r);
  fsh_rt_free(it);
  return made;
}

void fsh_rt_regex_close(fsh_rx_iter *it) {
  fsh_rt_free(it->built);
  fsh_rt_free(it->out);
  fsh_rx_close(&it->r);
  fsh_rt_free(it);
}

// s.search(re): where the first match starts, or -1.
int64_t fsh_rt_regex_search(const int32_t *code, fsh_str *s) {
  int64_t *out = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  int64_t at = fsh_rt_regex_match(code, s, out) ? out[0] : -1;
  fsh_rt_free(out);
  return at;
}

// Puts a string, or a union of a string and null with those tags, at the end of an array whose
// room the caller made.
static void fsh_rx_list_push(fsh_array *out, fsh_str *part, int32_t tagged, int32_t null_tag, int32_t string_tag) {
  int64_t size = tagged ? 16 : 8;
  if (out->length == out->capacity) {
    int64_t room = out->capacity * 2 + 4;
    char *grown = fsh_rt_array_alloc(room * size);
    if (out->length) memcpy(grown, out->data, out->length * size);
    fsh_rt_free(out->data);
    out->data = grown;
    out->capacity = room;
  }
  char *slot = out->data + out->length * size;
  if (tagged) {
    *(int32_t *)slot = part ? string_tag : null_tag;
    *(fsh_str **)(slot + 8) = part;
  } else *(fsh_str **)slot = part;
  out->length++;
}

// s.split(re, limit), as RegExp.prototype[Symbol.split] does it: the regex tried at each
// position in turn, the text between matches and every group's capture put in order. A
// capture that took no part is null in a tagged array. One search forward from q finds the
// first position where a sticky match would succeed, so it stands for trying each in turn.
void fsh_rt_regex_split(fsh_array *out, const int32_t *code, fsh_str *s, int64_t limit, int32_t tagged, int32_t null_tag, int32_t string_tag) {
  out->data = NULL;
  out->length = out->capacity = 0;
  fsh_rx r;
  fsh_rx_open(&r, code, s);
  int64_t *slots = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  uint64_t lim = (uint64_t)limit & UINT32_MAX;
  if (lim == 0) goto done;
  if (r.n == 0) {
    if (!fsh_rx_find(&r, 0, 1, slots)) fsh_rx_list_push(out, fsh_rt_str_slice(s, 0, 0, 1), tagged, null_tag, string_tag);
    goto done;
  }
  int64_t p = 0, q = 0;
  while (q < r.n) {
    if (!fsh_rx_find(&r, q, 0, slots) || slots[0] >= r.n) break;
    q = slots[0];
    int64_t e = slots[1] < r.n ? slots[1] : r.n;
    if (e == p) {
      q = fsh_rx_advance(&r, q);
      continue;
    }
    fsh_rx_list_push(out, fsh_rt_str_slice(s, p, q, 1), tagged, null_tag, string_tag);
    if ((uint64_t)out->length == lim) goto done;
    for (int32_t g = 1; g < code[0]; g++) {
      fsh_rx_list_push(out, slots[g * 2] < 0 ? NULL : fsh_rt_str_slice(s, slots[g * 2], slots[g * 2 + 1], 1), tagged, null_tag, string_tag);
      if ((uint64_t)out->length == lim) goto done;
    }
    p = q = e;
  }
  fsh_rx_list_push(out, fsh_rt_str_slice(s, p, r.n, 1), tagged, null_tag, string_tag);
done:
  fsh_rt_free(slots);
  fsh_rx_close(&r);
}

// s.match(re) with 'g': every match's text, or no array when there is none.
int fsh_rt_regex_match_all(fsh_array *out, const int32_t *code, fsh_str *s) {
  out->data = NULL;
  out->length = out->capacity = 0;
  fsh_rx_iter *it = fsh_rt_regex_iter(code, s, 1);
  while (fsh_rt_regex_next(it)) fsh_rx_list_push(out, fsh_rt_regex_capture(it, 0), 0, 0, 0);
  fsh_rt_regex_close(it);
  return out->length > 0;
}
`;

// The TLS half of the runtime, over OpenSSL, compiled into a program only when its IR calls
// `fsh_rt_tls_`, after the rest of the runtime, whose socket calls reach it through a socket's
// `tls_ops`. A TLS stream is a TcpStream whose reads and writes go through its SSL object.
export const TLS_NATIVE = String.raw`
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/x509v3.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/core_names.h>
#include <openssl/kdf.h>
#include <openssl/params.h>
#include <openssl/ecdsa.h>

// A stream's SSL object, or a listener's context its connections are made from. A clone of a
// stream may read on one thread while another writes, and OpenSSL's calls on one SSL object
// mustn't overlap, so each call holds the lock; none holds it while waiting.
typedef struct { SSL_CTX *ctx; SSL *ssl; pthread_mutex_t lock; } fsh_tls;

// OpenSSL writes to the socket itself, without the MSG_NOSIGNAL Linux needs to keep a closed
// peer from ending the program with SIGPIPE, so the signal is held back on this thread while it
// works, and one that came is taken. macOS sockets are made with SO_NOSIGPIPE.
#ifdef __APPLE__
#define FSH_TLS_QUIET(before) (void)(before)
#define FSH_TLS_LOUD(before) (void)(before)
#else
#define FSH_TLS_QUIET(before) fsh_tls_quiet(&(before))
#define FSH_TLS_LOUD(before) fsh_tls_loud(&(before))
static void fsh_tls_quiet(sigset_t *before) {
  sigset_t pipe_only;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &pipe_only, before);
}
static void fsh_tls_loud(sigset_t *before) {
  sigset_t pending, pipe_only;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  sigpending(&pending);
  if (sigismember(&pending, SIGPIPE) && !sigismember(before, SIGPIPE)) {
    int taken;
    sigwait(&pipe_only, &taken);
  }
  pthread_sigmask(SIG_SETMASK, before, NULL);
}
#endif

// The error codes for the certificate failures a client meets most.
static const char *fsh_tls_code(long verify) {
  switch (verify) {
    case X509_V_ERR_HOSTNAME_MISMATCH:
    case X509_V_ERR_IP_ADDRESS_MISMATCH: return "ERR_TLS_CERT_ALTNAME_INVALID";
    case X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY: return "UNABLE_TO_GET_ISSUER_CERT_LOCALLY";
    case X509_V_ERR_UNABLE_TO_VERIFY_LEAF_SIGNATURE: return "UNABLE_TO_VERIFY_LEAF_SIGNATURE";
    case X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT: return "DEPTH_ZERO_SELF_SIGNED_CERT";
    case X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN: return "SELF_SIGNED_CERT_IN_CHAIN";
    case X509_V_ERR_CERT_HAS_EXPIRED: return "CERT_HAS_EXPIRED";
    case X509_V_ERR_CERT_NOT_YET_VALID: return "CERT_NOT_YET_VALID";
    default: return "EPROTO";
  }
}

// What a failed SSL call means, with the lock held: 0 to wait, the way to wait in *writing; 1 for
// the end of the stream, when reading; or 5 with the reason. number is errno from the call.
static int32_t fsh_tls_failed(fsh_tls *t, int ret, int number, int reading, const char *syscall, int32_t *writing, fsh_str **message) {
  int error = SSL_get_error(t->ssl, ret);
  if (error == SSL_ERROR_WANT_READ || error == SSL_ERROR_WANT_WRITE) {
    *writing = error == SSL_ERROR_WANT_WRITE;
    return 0;
  }
  int handshake = !SSL_is_init_finished(t->ssl);
  if (error == SSL_ERROR_ZERO_RETURN && reading) return 1;
  long verify = SSL_get_verify_result(t->ssl);
  char text[320];
  int32_t failed;
  if (verify != X509_V_OK) {
    snprintf(text, sizeof text, "certificate verify failed: %s", X509_verify_cert_error_string(verify));
    failed = fsh_io_parts(message, text, fsh_tls_code(verify), syscall, NULL);
  } else if (error == SSL_ERROR_SYSCALL && number != 0) {
    errno = number;
    failed = fsh_io_failed(message, reading ? "can't read" : "can't write", syscall);
  } else if (error == SSL_ERROR_SYSCALL || error == SSL_ERROR_ZERO_RETURN) {
    failed = fsh_io_parts(message, handshake ? "the connection closed during the TLS handshake" : "the peer closed the TLS connection", "ECONNRESET", syscall, NULL);
  } else {
    const char *why = ERR_reason_error_string(ERR_peek_last_error());
    snprintf(text, sizeof text, "%s: %s", handshake ? "the TLS handshake failed" : "TLS failed", why ? why : "unknown error");
    failed = fsh_io_parts(message, text, "EPROTO", syscall, NULL);
  }
  ERR_clear_error();
  return failed;
}

static int32_t fsh_tls_read(fsh_socket *s, int64_t max, fsh_task *task, fsh_array *out, fsh_str **message) {
  fsh_tls *t = s->tls;
  char buffer[65536];
  size_t n = 0;
  int32_t writing = 0, done = 2;
  sigset_t before;
  pthread_mutex_lock(&t->lock);
  FSH_TLS_QUIET(before);
  ERR_clear_error();
  errno = 0;
  int ok = SSL_read_ex(t->ssl, buffer, (size_t)(max < (int64_t)sizeof buffer ? max : (int64_t)sizeof buffer), &n);
  if (!ok) done = fsh_tls_failed(t, ok, errno, 1, "read", &writing, message);
  FSH_TLS_LOUD(before);
  pthread_mutex_unlock(&t->lock);
  if (done == 2) {
    char *data = fsh_rt_alloc(n);
    memcpy(data, buffer, n);
    *out = (fsh_array){data, (int64_t)n, (int64_t)n};
    return 1;
  }
  if (done == 1) *out = (fsh_array){NULL, 0, 0};
  if (done == 0) fsh_io_wait(s->fd, writing, task);
  return done;
}

// Sends what is left past *written, finishing the handshake first, so writing nothing finishes
// it alone. A retried SSL_write_ex is given the same bytes, as OpenSSL requires.
static int32_t fsh_tls_write(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, fsh_str **message) {
  fsh_tls *t = s->tls;
  int32_t writing = 0, done = 1;
  sigset_t before;
  pthread_mutex_lock(&t->lock);
  FSH_TLS_QUIET(before);
  ERR_clear_error();
  errno = 0;
  if (!SSL_is_init_finished(t->ssl)) {
    int ok = SSL_do_handshake(t->ssl);
    if (ok != 1) done = fsh_tls_failed(t, ok, errno, 0, "write", &writing, message);
  }
  while (done == 1 && *written < bytes->length) {
    size_t n = 0;
    errno = 0;
    int ok = SSL_write_ex(t->ssl, bytes->data + *written, (size_t)(bytes->length - *written), &n);
    if (ok) *written += (int64_t)n;
    else done = fsh_tls_failed(t, ok, errno, 0, "write", &writing, message);
  }
  FSH_TLS_LOUD(before);
  pthread_mutex_unlock(&t->lock);
  if (done == 0) fsh_io_wait(s->fd, writing, task);
  return done;
}

static fsh_tls *fsh_tls_new(SSL_CTX *ctx, SSL *ssl) {
  fsh_tls *t = fsh_rt_alloc(sizeof(fsh_tls));
  t->ctx = ctx;
  t->ssl = ssl;
  pthread_mutex_init(&t->lock, NULL);
  return t;
}

static const fsh_tls_ops fsh_tls_calls;

// A listener's new connection, which handshakes as the server inside its first read or write.
static int fsh_tls_accepted(fsh_socket *listener, fsh_socket *conn) {
  fsh_tls *l = listener->tls;
  pthread_mutex_lock(&l->lock);
  SSL *ssl = SSL_new(l->ctx);
  pthread_mutex_unlock(&l->lock);
  if (!ssl) return 0;
  SSL_set_fd(ssl, conn->fd);
  SSL_set_accept_state(ssl);
  conn->tls = fsh_tls_new(NULL, ssl);
  conn->tls_ops = &fsh_tls_calls;
  return 1;
}

// Sends close_notify when it can without waiting, so the peer sees a clean end.
static void fsh_tls_release(fsh_socket *s) {
  fsh_tls *t = s->tls;
  if (t->ssl) {
    sigset_t before;
    FSH_TLS_QUIET(before);
    if (SSL_is_init_finished(t->ssl)) SSL_shutdown(t->ssl);
    SSL_free(t->ssl);
    ERR_clear_error();
    FSH_TLS_LOUD(before);
  }
  SSL_CTX_free(t->ctx);
  pthread_mutex_destroy(&t->lock);
  fsh_rt_free(t);
  s->tls = NULL;
}

// A half-close's close_notify, sent once the handshake is done; one that would wait is dropped,
// as release drops it, and the FIN that follows still ends the stream.
static void fsh_tls_shutdown(fsh_socket *s) {
  fsh_tls *t = s->tls;
  sigset_t before;
  pthread_mutex_lock(&t->lock);
  FSH_TLS_QUIET(before);
  if (t->ssl && SSL_is_init_finished(t->ssl)) SSL_shutdown(t->ssl);
  ERR_clear_error();
  FSH_TLS_LOUD(before);
  pthread_mutex_unlock(&t->lock);
}

static const fsh_tls_ops fsh_tls_calls = { fsh_tls_read, fsh_tls_write, fsh_tls_accepted, fsh_tls_release, fsh_tls_shutdown };

static SSL_CTX *fsh_tls_context(int server) {
  SSL_CTX *ctx = SSL_CTX_new(server ? TLS_server_method() : TLS_client_method());
  if (!ctx) return NULL;
  SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION);
  // A peer that closes without close_notify ends the stream, as HTTP servers often do.
  SSL_CTX_set_options(ctx, SSL_OP_IGNORE_UNEXPECTED_EOF);
  if (!server) SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
  return ctx;
}

// The client context trusting the system's certificates, made once, since loading them takes a
// while: OpenSSL's default paths, which a Homebrew OpenSSL points at the bundle it keeps.
static SSL_CTX *fsh_tls_system;
static pthread_once_t fsh_tls_system_once = PTHREAD_ONCE_INIT;
static void fsh_tls_system_load(void) {
  fsh_tls_system = fsh_tls_context(0);
  if (fsh_tls_system) SSL_CTX_set_default_verify_paths(fsh_tls_system);
}

// A BIO over a string's bytes.
static BIO *fsh_tls_bio(fsh_str *pem) {
  return BIO_new_mem_buf(pem->bytes, (int)pem->length);
}

static fsh_str *fsh_tls_said(const char *text) {
  return fsh_rt_str_from_cstring(text);
}

// Whether a name is a DNS host name: dot-separated labels of 1 to 63 letters, digits, hyphens and
// underscores, at most 253 bytes. What isn't one is refused here, before OpenSSL sees it.
// OpenSSL 4 refuses a few more, such as one-character names and labels starting or ending with
// a hyphen, which OpenSSL 3 checks against the certificate; those fail closed with the same error.
static int fsh_tls_host_name(const char *host) {
  size_t length = strlen(host), label = 0;
  if (length == 0 || length > 253) return 0;
  for (const char *c = host; *c; c++) {
    if (*c == '.') {
      if (label == 0) return 0;
      label = 0;
    } else if ((*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') || *c == '-' || *c == '_') {
      if (++label > 63) return 0;
    } else return 0;
  }
  return label > 0;
}

// Starts TLS as the client on a connected stream, verifying the server's certificate for name, a
// host name or an IP address, against the PEM certificates in ca, or the system's when ca is
// empty, as the ca option takes it. Gives why it can't, or an empty string.
fsh_str *fsh_rt_tls_client(fsh_socket *s, fsh_str *name, fsh_str *ca, fsh_str *alpn) {
  if (s->sim) return fsh_tls_said("TLS is not supported in simulation mode (FISH_SIM_SEED)");
  // A second session would replace the first, leaking it and racing a read through a clone.
  if (s->tls) return fsh_tls_said("the stream already speaks TLS");
  char *host = fsh_rt_str_cstring(name);
  if (!host || !host[0]) {
    fsh_rt_free(host);
    return fsh_tls_said("the server name to verify is empty or holds a NUL byte");
  }
  SSL_CTX *ctx;
  if (fsh_len(ca) == 0) {
    pthread_once(&fsh_tls_system_once, fsh_tls_system_load);
    ctx = fsh_tls_system;
    if (ctx) SSL_CTX_up_ref(ctx);
  } else {
    ctx = fsh_tls_context(0);
    int trusted = 0;
    if (ctx) {
      BIO *bio = fsh_tls_bio(ca);
      X509 *cert;
      while ((cert = PEM_read_bio_X509(bio, NULL, NULL, NULL))) {
        X509_STORE_add_cert(SSL_CTX_get_cert_store(ctx), cert);
        X509_free(cert);
        trusted++;
      }
      BIO_free(bio);
      ERR_clear_error();
    }
    if (ctx && !trusted) {
      SSL_CTX_free(ctx);
      fsh_rt_free(host);
      return fsh_tls_said("the 'ca' option holds no PEM certificate");
    }
  }
  SSL *ssl = ctx ? SSL_new(ctx) : NULL;
  if (!ssl) {
    SSL_CTX_free(ctx);
    fsh_rt_free(host);
    ERR_clear_error();
    return fsh_tls_said("can't set up TLS");
  }
  SSL_set_fd(ssl, s->fd);
  SSL_set_connect_state(ssl);
  // An absolute name's trailing dot names the same host. An address is checked
  // against the certificate's IP addresses and isn't sent as SNI, which takes only names. Any
  // name OpenSSL can't check against fails here, since a connection without the check would
  // take any certificate a trusted CA signed.
  size_t length = strlen(host);
  if (length > 1 && host[length - 1] == '.') host[--length] = 0;
  unsigned char address[16];
  int checked;
  if (inet_pton(AF_INET, host, address) == 1 || inet_pton(AF_INET6, host, address) == 1) checked = X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl), host);
  else checked = fsh_tls_host_name(host) && SSL_set_tlsext_host_name(ssl, host) && X509_VERIFY_PARAM_set1_host(SSL_get0_param(ssl), host, 0);
  if (!checked) {
    char text[400];
    snprintf(text, sizeof text, "'%.200s' isn't a host name or IP address a certificate can be checked against", host);
    SSL_free(ssl);
    SSL_CTX_free(ctx);
    fsh_rt_free(host);
    ERR_clear_error();
    return fsh_tls_said(text);
  }
  fsh_rt_free(host);
  // The protocols offered, as "h2,http/1.1", in the wire form ALPN sends: each name after its length.
  if (fsh_len(alpn) > 0) {
    char *list = fsh_rt_str_cstring(alpn);
    unsigned char wire[256];
    size_t at = 0, from = 0, n = list ? strlen(list) : 0;
    for (size_t i = 0; list && i <= n; i++) {
      if (i < n && list[i] != ',') continue;
      size_t len = i - from;
      if (len > 0 && len < 256 && at + 1 + len <= sizeof wire) {
        wire[at++] = (unsigned char)len;
        memcpy(wire + at, list + from, len);
        at += len;
      }
      from = i + 1;
    }
    fsh_rt_free(list);
    if (at > 0) SSL_set_alpn_protos(ssl, wire, (unsigned int)at);
  }
  s->tls = fsh_tls_new(ctx, ssl);
  s->tls_ops = &fsh_tls_calls;
  return fsh_tls_said("");
}

// A server's choice from what a client offers: h2 before http/1.1, and nothing when it offers
// neither, so a client that asked for something else carries on without ALPN.
static int fsh_tls_alpn_select(SSL *ssl, const unsigned char **out, unsigned char *outlen, const unsigned char *in, unsigned int inlen, void *arg) {
  static const unsigned char ours[] = "\x02h2\x08http/1.1";
  (void)ssl;
  (void)arg;
  if (SSL_select_next_proto((unsigned char **)out, outlen, ours, sizeof ours - 1, in, inlen) == OPENSSL_NPN_NEGOTIATED) return SSL_TLSEXT_ERR_OK;
  return SSL_TLSEXT_ERR_NOACK;
}

// The protocol ALPN chose for a stream once its handshake is done, or an empty string.
fsh_str *fsh_rt_tls_protocol(fsh_socket *s) {
  const unsigned char *p = NULL;
  unsigned int n = 0;
  if (s->tls && ((fsh_tls *)s->tls)->ssl) SSL_get0_alpn_selected(((fsh_tls *)s->tls)->ssl, &p, &n);
  char text[256];
  if (!p || n >= sizeof text) n = 0;
  if (n > 0) memcpy(text, p, n);
  text[n] = 0;
  return fsh_tls_said(text);
}

// A server context for the PEM certificate chain in cert and its private key in key, or NULL with
// why it can't be made in *why.
static SSL_CTX *fsh_tls_server(fsh_str *cert, fsh_str *key, const char **why) {
  SSL_CTX *ctx = fsh_tls_context(1);
  if (!ctx) {
    *why = "can't set up TLS";
    return NULL;
  }
  *why = NULL;
  BIO *bio = fsh_tls_bio(cert);
  X509 *leaf = PEM_read_bio_X509(bio, NULL, NULL, NULL);
  if (!leaf || !SSL_CTX_use_certificate(ctx, leaf)) *why = "the TLS 'cert' holds no PEM certificate";
  X509_free(leaf);
  X509 *more;
  while (!*why && (more = PEM_read_bio_X509(bio, NULL, NULL, NULL))) {
    if (!SSL_CTX_add0_chain_cert(ctx, more)) X509_free(more);
  }
  BIO_free(bio);
  if (!*why) {
    bio = fsh_tls_bio(key);
    EVP_PKEY *pkey = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (!pkey || !SSL_CTX_use_PrivateKey(ctx, pkey)) *why = "the TLS 'key' holds no PEM private key";
    else if (!SSL_CTX_check_private_key(ctx)) *why = "the TLS 'key' isn't the private key of the 'cert' certificate";
    EVP_PKEY_free(pkey);
  }
  ERR_clear_error();
  if (*why) {
    SSL_CTX_free(ctx);
    return NULL;
  }
  SSL_CTX_set_alpn_select_cb(ctx, fsh_tls_alpn_select, NULL);
  return ctx;
}

// A certificate name as Node's X509Certificate gives it: an attribute a line, with control
// characters escaped, so none holds the separator fsh_rt_tls_session puts between fields.
static void fsh_tls_name(BIO *out, X509_NAME *name) {
  X509_NAME_print_ex(out, name, 0, (XN_FLAG_SEP_MULTILINE | XN_FLAG_FN_SN | ASN1_STRFLGS_ESC_2253 | ASN1_STRFLGS_ESC_CTRL | ASN1_STRFLGS_UTF8_CONVERT) & ~ASN1_STRFLGS_ESC_MSB);
}

// What a stream's TLS session agreed, once its handshake is done, as fields each ended by a \001
// byte: the version, the cipher suite and the ALPN protocol, then, when the peer sent a
// certificate, its subject, issuer, start and end of validity and SHA-256 fingerprint. Otherwise
// why it can't, with no \001 in it.
fsh_str *fsh_rt_tls_session(fsh_socket *s) {
  fsh_tls *t = s->tls;
  if (!t || !t->ssl) return fsh_tls_said("the stream doesn't speak TLS");
  BIO *out = BIO_new(BIO_s_mem());
  if (!out) return fsh_tls_said("can't read the TLS session");
  pthread_mutex_lock(&t->lock);
  if (!SSL_is_init_finished(t->ssl)) {
    pthread_mutex_unlock(&t->lock);
    BIO_free(out);
    return fsh_tls_said("the TLS handshake hasn't finished; it runs in the stream's first read or write");
  }
  const unsigned char *alpn = NULL;
  unsigned int n = 0;
  SSL_get0_alpn_selected(t->ssl, &alpn, &n);
  BIO_printf(out, "%s\001%s\001", SSL_get_version(t->ssl), SSL_get_cipher_name(t->ssl));
  if (alpn && n > 0) BIO_write(out, alpn, (int)n);
  BIO_write(out, "\001", 1);
  X509 *peer = SSL_get0_peer_certificate(t->ssl);
  if (peer) {
    unsigned char md[EVP_MAX_MD_SIZE];
    unsigned int length = 0;
    fsh_tls_name(out, X509_get_subject_name(peer));
    BIO_write(out, "\001", 1);
    fsh_tls_name(out, X509_get_issuer_name(peer));
    BIO_write(out, "\001", 1);
    ASN1_TIME_print(out, X509_get0_notBefore(peer));
    BIO_write(out, "\001", 1);
    ASN1_TIME_print(out, X509_get0_notAfter(peer));
    BIO_write(out, "\001", 1);
    if (X509_digest(peer, EVP_sha256(), md, &length)) {
      for (unsigned int i = 0; i < length; i++) BIO_printf(out, i == 0 ? "%02X" : ":%02X", md[i]);
    }
    BIO_write(out, "\001", 1);
  }
  pthread_mutex_unlock(&t->lock);
  BIO_write(out, "", 1);
  char *text = NULL;
  BIO_get_mem_data(out, &text);
  fsh_str *said = fsh_tls_said(text);
  BIO_free(out);
  ERR_clear_error();
  return said;
}

// Has a listener's connections speak TLS as the server, with the PEM certificate chain in cert
// and its private key in key. Gives why it can't, or an empty string.
fsh_str *fsh_rt_tls_listen(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  if (listener->sim) return fsh_tls_said("TLS is not supported in simulation mode (FISH_SIM_SEED)");
  const char *why;
  SSL_CTX *ctx = fsh_tls_server(cert, key, &why);
  if (!ctx) return fsh_tls_said(why);
  listener->tls = fsh_tls_new(ctx, NULL);
  listener->tls_ops = &fsh_tls_calls;
  return fsh_tls_said("");
}

// Swaps a TLS listener's context for one made from a new certificate chain and key, once they're
// checked, so connections accepted from then on use them. Each open connection's SSL object holds
// its own reference to the context it was made from, so freeing the old one here drops none.
fsh_str *fsh_rt_tls_reload(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  fsh_tls *t = listener->tls;
  if (!t || t->ssl) return fsh_tls_said("the listener doesn't speak TLS");
  const char *why;
  SSL_CTX *ctx = fsh_tls_server(cert, key, &why);
  if (!ctx) return fsh_tls_said(why);
  pthread_mutex_lock(&t->lock);
  SSL_CTX *old = t->ctx;
  t->ctx = ctx;
  pthread_mutex_unlock(&t->lock);
  SSL_CTX_free(old);
  return fsh_tls_said("");
}

// Into out, 32 bytes, 16 for MD5 and 20 for SHA-1: SHA-256 of data (0), HMAC-SHA-256 of data keyed by key (1),
// PBKDF2-HMAC-SHA-256 of the password key salted with data over rounds (2), MD5 of data (3), or
// SHA-1 of data (4).
// 1 when OpenSSL did it; each call's own success value is checked, as they differ.
int64_t fsh_rt_crypto_digest(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, int64_t rounds, uint8_t *out) {
  unsigned int n = 0;
  int ok = 0;
  switch (which) {
    case 0: ok = EVP_Digest(data, (size_t)length, out, &n, EVP_sha256(), NULL) == 1 && n == 32; break;
    case 1: ok = HMAC(EVP_sha256(), key, (int)key_length, data, (size_t)length, out, &n) != NULL && n == 32; break;
    case 2: ok = rounds > 0 && rounds <= INT_MAX && PKCS5_PBKDF2_HMAC((const char *)key, (int)key_length, data, (int)length, (int)rounds, EVP_sha256(), 32, out) == 1; break;
    case 3: ok = EVP_Digest(data, (size_t)length, out, &n, EVP_md5(), NULL) == 1 && n == 16; break;
    case 4: ok = EVP_Digest(data, (size_t)length, out, &n, EVP_sha1(), NULL) == 1 && n == 20; break;
  }
  ERR_clear_error();
  return ok;
}

// std:auth's JWT algorithms by number: HS256 (0), HS384 (1), HS512 (2), RS256 (3), ES256 (4) and
// EdDSA (5), whose Ed25519 hashes inside the signature.
static const EVP_MD *fsh_jwt_md(int64_t which) {
  return which == 1 ? EVP_sha384() : which == 2 ? EVP_sha512() : which == 5 ? NULL : EVP_sha256();
}

// A PEM key of the kind the algorithm signs with: RSA, P-256 or Ed25519, or NULL.
static EVP_PKEY *fsh_jwt_key(int64_t which, const uint8_t *key, int64_t length, int private) {
  BIO *b = BIO_new_mem_buf(key, (int)length);
  if (b == NULL) return NULL;
  EVP_PKEY *k = private ? PEM_read_bio_PrivateKey(b, NULL, NULL, NULL) : PEM_read_bio_PUBKEY(b, NULL, NULL, NULL);
  BIO_free(b);
  if (k == NULL) return NULL;
  char group[32] = "";
  size_t n = 0;
  int fits = which == 3 ? EVP_PKEY_is_a(k, "RSA") && EVP_PKEY_get_bits(k) >= 2048
    : which == 4 ? EVP_PKEY_is_a(k, "EC") && EVP_PKEY_get_utf8_string_param(k, OSSL_PKEY_PARAM_GROUP_NAME, group, sizeof group, &n) == 1 && strcmp(group, "prime256v1") == 0
    : EVP_PKEY_is_a(k, "ED25519");
  if (!fits) { EVP_PKEY_free(k); return NULL; }
  return k;
}

// Signs data with the key into out, which holds 1024 bytes, giving the signature's length; -1
// when the key isn't one the algorithm takes. ES256's is JWS's 64 bytes of r then s, not DER.
int64_t fsh_rt_crypto_sign(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, uint8_t *out) {
  int64_t made = -1;
  if (which <= 2) {
    unsigned int n = 0;
    if (HMAC(fsh_jwt_md(which), key, (int)key_length, data, (size_t)length, out, &n) != NULL) made = n;
    ERR_clear_error();
    return made;
  }
  EVP_PKEY *k = fsh_jwt_key(which, key, key_length, 1);
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  uint8_t der[1024];
  size_t n = sizeof der;
  if (k != NULL && ctx != NULL && EVP_DigestSignInit(ctx, NULL, fsh_jwt_md(which), NULL, k) == 1 && EVP_DigestSign(ctx, der, &n, data, (size_t)length) == 1) {
    if (which != 4) { memcpy(out, der, n); made = (int64_t)n; }
    else {
      const uint8_t *at = der;
      ECDSA_SIG *sig = d2i_ECDSA_SIG(NULL, &at, (long)n);
      if (sig != NULL && BN_bn2binpad(ECDSA_SIG_get0_r(sig), out, 32) == 32 && BN_bn2binpad(ECDSA_SIG_get0_s(sig), out + 32, 32) == 32) made = 64;
      ECDSA_SIG_free(sig);
    }
  }
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(k);
  ERR_clear_error();
  return made;
}

// Whether sig is data's signature under the key: 1 when it is, 0 when it isn't, -1 when the key
// isn't one the algorithm takes. An HMAC is compared in constant time.
int64_t fsh_rt_crypto_verify(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length) {
  if (which <= 2) {
    uint8_t mac[EVP_MAX_MD_SIZE];
    unsigned int n = 0;
    int64_t ok = HMAC(fsh_jwt_md(which), key, (int)key_length, data, (size_t)length, mac, &n) != NULL && (int64_t)n == sig_length && CRYPTO_memcmp(mac, sig, n) == 0;
    ERR_clear_error();
    return ok;
  }
  EVP_PKEY *k = fsh_jwt_key(which, key, key_length, 0);
  if (k == NULL) { ERR_clear_error(); return -1; }
  uint8_t der[128];
  const uint8_t *given = sig;
  size_t given_length = (size_t)sig_length;
  int64_t ok = 0;
  int shaped = 1;
  if (which == 4) {
    shaped = 0;
    ECDSA_SIG *es = sig_length == 64 ? ECDSA_SIG_new() : NULL;
    BIGNUM *r = es != NULL ? BN_bin2bn(sig, 32, NULL) : NULL;
    BIGNUM *s = es != NULL ? BN_bin2bn(sig + 32, 32, NULL) : NULL;
    if (r != NULL && s != NULL && ECDSA_SIG_set0(es, r, s) == 1) {
      uint8_t *at = der;
      int n = i2d_ECDSA_SIG(es, &at);
      if (n > 0) { given = der; given_length = (size_t)n; shaped = 1; }
    } else { BN_free(r); BN_free(s); }
    ECDSA_SIG_free(es);
  }
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  if (shaped && ctx != NULL && EVP_DigestVerifyInit(ctx, NULL, fsh_jwt_md(which), NULL, k) == 1) ok = EVP_DigestVerify(ctx, given, given_length, data, (size_t)length) == 1;
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(k);
  ERR_clear_error();
  return ok;
}

// A password's hash into out: argon2id (0) with a KiB of memory, b passes and c lanes, run on one
// thread, or scrypt (1) with N = a, r = b and p = c. 1 when done, 0 when the parameters were
// refused, -1 when this OpenSSL has no Argon2, which came in 3.2.
int64_t fsh_rt_crypto_kdf(int64_t kind, const uint8_t *password, int64_t password_length, const uint8_t *salt, int64_t salt_length, int64_t a, int64_t b, int64_t c, uint8_t *out, int64_t out_length) {
  int64_t ok = 0;
  if (kind == 1) ok = EVP_PBE_scrypt((const char *)password, (size_t)password_length, salt, (size_t)salt_length, (uint64_t)a, (uint64_t)b, (uint64_t)c, (uint64_t)1 << 31, out, (size_t)out_length) == 1;
  else {
#if OPENSSL_VERSION_NUMBER >= 0x30200000L
    EVP_KDF *kdf = EVP_KDF_fetch(NULL, "ARGON2ID", NULL);
    EVP_KDF_CTX *ctx = kdf != NULL ? EVP_KDF_CTX_new(kdf) : NULL;
    if (ctx == NULL) ok = -1;
    else {
      uint32_t memory = (uint32_t)a, passes = (uint32_t)b, lanes = (uint32_t)c, threads = 1;
      OSSL_PARAM params[] = {
        OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_PASSWORD, (void *)password, (size_t)password_length),
        OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_SALT, (void *)salt, (size_t)salt_length),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ITER, &passes),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_THREADS, &threads),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ARGON2_LANES, &lanes),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ARGON2_MEMCOST, &memory),
        OSSL_PARAM_construct_end(),
      };
      ok = EVP_KDF_derive(ctx, out, (size_t)out_length, params) == 1;
    }
    EVP_KDF_CTX_free(ctx);
    EVP_KDF_free(kdf);
#else
    ok = -1;
#endif
  }
  ERR_clear_error();
  return ok;
}

// Why the crypto calls can't work: nothing, with OpenSSL linked.
const char *fsh_rt_crypto_missing(void) {
  return "";
}
`;

// The runtime's TLS calls where OpenSSL wasn't found: each says why and how to get it.
export function tlsStub(why: string): string {
  const said = JSON.stringify(why);
  return String.raw`
fsh_str *fsh_rt_tls_client(fsh_socket *s, fsh_str *name, fsh_str *ca, fsh_str *alpn) {
  return fsh_rt_str_from_cstring(${said});
}

fsh_str *fsh_rt_tls_protocol(fsh_socket *s) {
  return fsh_rt_str_from_cstring("");
}

fsh_str *fsh_rt_tls_listen(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  return fsh_rt_str_from_cstring(${said});
}

fsh_str *fsh_rt_tls_reload(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  return fsh_rt_str_from_cstring(${said});
}

fsh_str *fsh_rt_tls_session(fsh_socket *s) {
  return fsh_rt_str_from_cstring(${said});
}

int64_t fsh_rt_crypto_digest(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, int64_t rounds, uint8_t *out) {
  return 0;
}

int64_t fsh_rt_crypto_sign(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, uint8_t *out) {
  return -2;
}

int64_t fsh_rt_crypto_verify(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length) {
  return -2;
}

int64_t fsh_rt_crypto_kdf(int64_t kind, const uint8_t *password, int64_t password_length, const uint8_t *salt, int64_t salt_length, int64_t a, int64_t b, int64_t c, uint8_t *out, int64_t out_length) {
  return -2;
}

const char *fsh_rt_crypto_missing(void) {
  return ${said};
}
`;
}

// The zlib half of the runtime, a unit of its own compiled into a program, with -lz linked, only
// when its IR calls it. One call runs a whole compression or decompression into a buffer,
// then a second copies it out.
export const ZLIB_NATIVE = String.raw`
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

// The most input given zlib at once, as its counts are 32-bit; a test lowers it to feed several.
#ifndef FSH_ZLIB_CHUNK
#define FSH_ZLIB_CHUNK UINT_MAX
#endif

// The output, or on failure zlib's message, and its length.
typedef struct { uint8_t *data; int64_t length; } fsh_zlib_run;

static void *fsh_zlib_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

// A failure: zlib's message when it gave one, else the message passed in.
static fsh_zlib_run *fsh_zlib_fail(z_stream *s, fsh_zlib_run *r, int err, const char *own, int64_t *result) {
  const char *message = s->msg ? s->msg : own;
  size_t n = strlen(message);
  r->data = fsh_zlib_grow(r->data, n);
  memcpy(r->data, message, n);
  r->length = (int64_t)n;
  result[0] = 1;
  result[1] = err;
  result[2] = r->length;
  return r;
}

// Deflates or inflates data whole. windowBits picks the format: 15 zlib, 31 gzip, -15 raw, and
// 47 either zlib or gzip when inflating, as unzip does, each with a smaller window as asked.
// result is [failed, errno, length]. limit, unless it is -1, is the most output a run may give:
// past it the run stops with result[0] 2. A dictionary of length 0 is none.
fsh_zlib_run *fsh_rt_zlib_run(int64_t inflating, int64_t bits, int64_t level, int64_t memory, int64_t strategy, const uint8_t *dictionary, int64_t words, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) {
  fsh_zlib_run *r = fsh_zlib_grow(NULL, sizeof *r);
  r->data = NULL;
  r->length = 0;
  z_stream s;
  memset(&s, 0, sizeof s);
  int err = inflating ? inflateInit2(&s, (int)bits) : deflateInit2(&s, (int)level, Z_DEFLATED, (int)bits, (int)memory, (int)strategy);
  if (err != Z_OK) return fsh_zlib_fail(&s, r, err, "Init error", result);
  // As node does: deflate and raw inflate take the dictionary up front, a zlib stream asks for it
  // with Z_NEED_DICT, and gzip has no place for one.
  if (words > 0 && bits < 16 && (!inflating || bits < 0)) {
    err = inflating ? inflateSetDictionary(&s, dictionary, (uInt)words) : deflateSetDictionary(&s, dictionary, (uInt)words);
    if (err != Z_OK) {
      fsh_zlib_fail(&s, r, err, "Failed to set dictionary", result);
      if (inflating) inflateEnd(&s); else deflateEnd(&s);
      return r;
    }
  }
  // Concatenated gzip members are read as one; unzip does so once
  // its input starts as gzip.
  int members = bits == 31 || (bits == 47 && length >= 2 && data[0] == 0x1f && data[1] == 0x8b);
  // The buffer never grows past one byte more than the limit, the byte that shows it was passed.
  // A limit past what size_t holds, as std's default 2^53 - 1 is on wasm32, is no limit.
  size_t most = limit >= 0 && (uint64_t)limit < SIZE_MAX ? (size_t)limit + 1 : SIZE_MAX;
  size_t cap = inflating ? ((size_t)length > (SIZE_MAX - 64) / 4 ? SIZE_MAX : (size_t)length * 4 + 64) : deflateBound(&s, (uLong)length);
  if (cap > most) cap = most;
  r->data = fsh_zlib_grow(NULL, cap);
  const uint8_t *next = data;
  int64_t left = length;
  for (;;) {
    if (s.avail_in == 0 && left > 0) {
      s.next_in = (Bytef *)next;
      s.avail_in = left > FSH_ZLIB_CHUNK ? FSH_ZLIB_CHUNK : (uInt)left;
      next += s.avail_in;
      left -= s.avail_in;
    }
    if ((size_t)r->length == cap) {
      cap = cap > most / 2 ? most : cap * 2;
      r->data = fsh_zlib_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    s.next_out = r->data + r->length;
    s.avail_out = room > UINT_MAX ? UINT_MAX : (uInt)room;
    uInt before = s.avail_out;
    // Z_FINISH only once the last of the input is in: deflate would end the stream at the first chunk.
    int flush = left > 0 ? Z_NO_FLUSH : Z_FINISH;
    err = inflating ? inflate(&s, flush) : deflate(&s, flush);
    r->length += before - s.avail_out;
    if (limit >= 0 && r->length > limit) {
      if (inflating) inflateEnd(&s); else deflateEnd(&s);
      r->length = 0;
      result[0] = 2;
      result[1] = 0;
      result[2] = 0;
      return r;
    }
    if (err == Z_STREAM_END) {
      // Trailing zero bytes are padding; anything else starts another member.
      if (!inflating || !members || (s.avail_in == 0 && left == 0) || (s.avail_in > 0 ? *s.next_in : *next) == 0) break;
      inflateReset(&s);
      continue;
    }
    // inflateSetDictionary fails with Z_DATA_ERROR, as bad input does; node reports it as
    // Z_NEED_DICT to tell the two apart.
    if (err == Z_NEED_DICT && words > 0) {
      if (inflateSetDictionary(&s, dictionary, (uInt)words) == Z_OK) continue;
      fsh_zlib_fail(&s, r, Z_NEED_DICT, "Bad dictionary", result);
      inflateEnd(&s);
      return r;
    }
    if (err == Z_OK || err == Z_BUF_ERROR) {
      if (s.avail_out == 0 || (s.avail_in == 0 && left > 0)) continue;
    }
    fsh_zlib_fail(&s, r, err, err == Z_NEED_DICT ? "Missing dictionary" : err == Z_OK || err == Z_BUF_ERROR ? "unexpected end of file" : "Zlib error", result);
    if (inflating) inflateEnd(&s); else deflateEnd(&s);
    return r;
  }
  if (inflating) inflateEnd(&s); else deflateEnd(&s);
  result[0] = 0;
  result[1] = 0;
  result[2] = r->length;
  return r;
}

// Copies a run's bytes, its output or its message, to out, and frees the run.
void fsh_rt_zlib_take(fsh_zlib_run *r, uint8_t *out) {
  if (r->length > 0) memcpy(out, r->data, (size_t)r->length);
  free(r->data);
  free(r);
}

// A deflate stream kept open across a streamed body's chunks; bits picks the format as above.
z_stream *fsh_rt_zlib_open(int64_t bits, int64_t level) {
  z_stream *s = fsh_zlib_grow(NULL, sizeof *s);
  memset(s, 0, sizeof *s);
  if (deflateInit2(s, (int)level, Z_DEFLATED, (int)bits, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return s;
}

// Deflates one chunk, flushed with Z_SYNC_FLUSH so what it gives can be sent at once, or with
// finish the last, ending the stream. result is as fsh_rt_zlib_run's; take the bytes with
// fsh_rt_zlib_take.
fsh_zlib_run *fsh_rt_zlib_push(z_stream *s, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) {
  fsh_zlib_run *r = fsh_zlib_grow(NULL, sizeof *r);
  size_t cap = deflateBound(s, (uLong)length) + 64;
  r->data = fsh_zlib_grow(NULL, cap);
  r->length = 0;
  const uint8_t *next = data;
  int64_t left = length;
  for (;;) {
    if (s->avail_in == 0 && left > 0) {
      s->next_in = (Bytef *)next;
      s->avail_in = left > FSH_ZLIB_CHUNK ? FSH_ZLIB_CHUNK : (uInt)left;
      next += s->avail_in;
      left -= s->avail_in;
    }
    if ((size_t)r->length == cap) {
      cap *= 2;
      r->data = fsh_zlib_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    s->next_out = r->data + r->length;
    s->avail_out = room > UINT_MAX ? UINT_MAX : (uInt)room;
    uInt before = s->avail_out;
    int err = deflate(s, left > 0 ? Z_NO_FLUSH : finish ? Z_FINISH : Z_SYNC_FLUSH);
    r->length += before - s->avail_out;
    if (err == Z_STREAM_END) break;
    if (err != Z_OK && err != Z_BUF_ERROR) return fsh_zlib_fail(s, r, err, "Zlib error", result);
    // A flush is complete once deflate leaves room in the output.
    if (!finish && left == 0 && s->avail_in == 0 && s->avail_out != 0) break;
  }
  result[0] = 0;
  result[1] = 0;
  result[2] = r->length;
  return r;
}

void fsh_rt_zlib_close(z_stream *s) {
  deflateEnd(s);
  free(s);
}
`;

// The brotli half where libbrotli wasn't found: std:zlib's brotli functions are compiled into every
// program importing it, so only a call of one says how to install it.
export function brotliStub(why: string): string {
  const said = JSON.stringify(why + "\n");
  return String.raw`
#include <stdint.h>
void fsh_rt_panic(const char *message);
void *fsh_rt_brotli_open(int64_t quality) { fsh_rt_panic(${said}); return 0; }
void *fsh_rt_brotli_push(void *s, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) { fsh_rt_panic(${said}); return 0; }
void fsh_rt_brotli_take(void *r, uint8_t *out) { fsh_rt_panic(${said}); }
void fsh_rt_brotli_close(void *s) {}
void *fsh_rt_brotli_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) { fsh_rt_panic(${said}); return 0; }
`;
}

// The brotli half of the runtime, a unit of its own compiled into a program, with libbrotlienc
// and libbrotlidec linked, only when its IR calls it. An encoder is kept open across a body's chunks, as the
// zlib half's deflate streams are, and each chunk's output is copied out as a zlib run's is.
export const BROTLI_NATIVE = String.raw`
#include <brotli/decode.h>
#include <brotli/encode.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint8_t *data; int64_t length; } fsh_brotli_run;

static void *fsh_brotli_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

BrotliEncoderState *fsh_rt_brotli_open(int64_t quality) {
  BrotliEncoderState *s = BrotliEncoderCreateInstance(NULL, NULL, NULL);
  if (!s) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  BrotliEncoderSetParameter(s, BROTLI_PARAM_QUALITY, (uint32_t)quality);
  return s;
}

// Compresses one chunk, flushed so what it gives can be sent at once, or with finish the last,
// ending the stream. result is [failed, 0, length]; take the bytes with fsh_rt_brotli_take.
fsh_brotli_run *fsh_rt_brotli_push(BrotliEncoderState *s, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) {
  fsh_brotli_run *r = fsh_brotli_grow(NULL, sizeof *r);
  size_t cap = (size_t)length + 1024;
  r->data = fsh_brotli_grow(NULL, cap);
  r->length = 0;
  size_t in = (size_t)length;
  const uint8_t *next = data;
  BrotliEncoderOperation op = finish ? BROTLI_OPERATION_FINISH : BROTLI_OPERATION_FLUSH;
  result[0] = 0;
  for (;;) {
    if ((size_t)r->length == cap) {
      cap *= 2;
      r->data = fsh_brotli_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    uint8_t *at = r->data + r->length;
    if (!BrotliEncoderCompressStream(s, op, &in, &next, &room, &at, NULL)) {
      result[0] = 1;
      break;
    }
    r->length = at - r->data;
    if (in == 0 && !BrotliEncoderHasMoreOutput(s) && (!finish || BrotliEncoderIsFinished(s))) break;
  }
  result[1] = 0;
  result[2] = r->length;
  return r;
}

void fsh_rt_brotli_take(fsh_brotli_run *r, uint8_t *out) {
  if (r->length > 0) memcpy(out, r->data, (size_t)r->length);
  free(r->data);
  free(r);
}

void fsh_rt_brotli_close(BrotliEncoderState *s) {
  BrotliEncoderDestroyInstance(s);
}

// Compresses, or with decoding decompresses, data whole. params holds a value for each parameter
// id, -1 for one not given. result is [failed, errno, length]: failed is 1 for a decoder error,
// whose name the run holds, 2 for output past limit, 3 for input that ends early, and 4 for a
// parameter the coder refused.
fsh_brotli_run *fsh_rt_brotli_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) {
  fsh_brotli_run *r = fsh_brotli_grow(NULL, sizeof *r);
  r->data = NULL;
  r->length = 0;
  result[0] = 0;
  result[1] = 0;
  result[2] = 0;
  BrotliEncoderState *enc = decoding ? NULL : BrotliEncoderCreateInstance(NULL, NULL, NULL);
  BrotliDecoderState *dec = decoding ? BrotliDecoderCreateInstance(NULL, NULL, NULL) : NULL;
  if (!enc && !dec) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  for (int64_t i = 0; i < count; i++) {
    if (params[i] < 0) continue;
    int set = decoding ? BrotliDecoderSetParameter(dec, (BrotliDecoderParameter)i, (uint32_t)params[i]) : BrotliEncoderSetParameter(enc, (BrotliEncoderParameter)i, (uint32_t)params[i]);
    if (!set) {
      result[0] = 4;
      goto done;
    }
  }
  // The buffer never grows past one byte more than the limit, the byte that shows it was passed.
  size_t most = limit >= 0 && (uint64_t)limit < SIZE_MAX ? (size_t)limit + 1 : SIZE_MAX;
  size_t cap = decoding ? (size_t)length * 4 + 64 : BrotliEncoderMaxCompressedSize((size_t)length) + 64;
  if (cap > most) cap = most;
  r->data = fsh_brotli_grow(NULL, cap);
  size_t in = (size_t)length;
  const uint8_t *next = data;
  for (;;) {
    if ((size_t)r->length == cap) {
      cap = cap > most / 2 ? most : cap * 2;
      r->data = fsh_brotli_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    uint8_t *at = r->data + r->length;
    int finished;
    if (decoding) {
      BrotliDecoderResult got = BrotliDecoderDecompressStream(dec, &in, &next, &room, &at, NULL);
      r->length = at - r->data;
      if (got == BROTLI_DECODER_RESULT_ERROR) {
        BrotliDecoderErrorCode code = BrotliDecoderGetErrorCode(dec);
        const char *name = BrotliDecoderErrorString(code);
        size_t n = strlen(name);
        r->data = fsh_brotli_grow(r->data, n);
        memcpy(r->data, name, n);
        r->length = (int64_t)n;
        result[0] = 1;
        result[1] = (int64_t)code;
        goto done;
      }
      if (got == BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT) {
        r->length = 0;
        result[0] = 3;
        goto done;
      }
      finished = got == BROTLI_DECODER_RESULT_SUCCESS;
    } else {
      if (!BrotliEncoderCompressStream(enc, BROTLI_OPERATION_FINISH, &in, &next, &room, &at, NULL)) {
        r->length = 0;
        result[0] = 4;
        goto done;
      }
      r->length = at - r->data;
      finished = BrotliEncoderIsFinished(enc);
    }
    if (limit >= 0 && r->length > limit) {
      r->length = 0;
      result[0] = 2;
      goto done;
    }
    if (finished) break;
  }
done:
  if (enc) BrotliEncoderDestroyInstance(enc);
  if (dec) BrotliDecoderDestroyInstance(dec);
  result[2] = r->length;
  return r;
}
`;

// The SQLite half of the runtime, a unit of its own compiled into a program, with -lsqlite3
// linked, only when its IR calls it. Std's sqlite module runs every call here on the blocking
// pool, a statement at a time for each connection.
export const SQLITE_NATIVE = String.raw`
#include <limits.h>
#include <pthread.h>
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A connection, counted: each Database sharing it, each statement made from it and each job
// running on it holds a count, and the last release closes it. db is NULL once close() has run.
// lock is held for a whole statement's run, so tasks sharing a connection take turns at it.
// error is the runtime's own message for the last failure, or NULL when SQLite holds it. before
// is the connection's total changes as a run began.
typedef struct {
  sqlite3 *db;
  pthread_mutex_t lock;
  int64_t refs;
  const char *error;
  int before;
} fsh_sqlite_db;

// A statement, counted like its connection, which it holds a count of, and the JSON of a row.
typedef struct {
  fsh_sqlite_db *db;
  sqlite3_stmt *stmt;
  int64_t refs;
  char *row;
  size_t length, cap;
} fsh_sqlite_stmt;

// Handles cross to Fish as integers: a blocking task may hold a number, never a raw pointer.
static fsh_sqlite_db *fsh_sqlite_db_of(int64_t handle) { return (fsh_sqlite_db *)(intptr_t)handle; }
static fsh_sqlite_stmt *fsh_sqlite_stmt_of(int64_t handle) { return (fsh_sqlite_stmt *)(intptr_t)handle; }

static void *fsh_sqlite_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

// A connection not yet opened, so its owner exists before the blocking task that opens it.
int64_t fsh_rt_sqlite_database(void) {
  fsh_sqlite_db *d = fsh_sqlite_grow(NULL, sizeof *d);
  d->db = NULL;
  d->refs = 1;
  d->error = NULL;
  d->before = 0;
  pthread_mutex_init(&d->lock, NULL);
  return (int64_t)(intptr_t)d;
}

// Opens the file at path, made if it isn't there unless readonly, or a database in memory for
// ":memory:". A connection another holds waits up to timeout milliseconds for it rather than
// failing at once.
int64_t fsh_rt_sqlite_open(int64_t handle, const char *path, int64_t readonly, int64_t timeout, int64_t wal) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  int flags = readonly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE;
  int rc = sqlite3_open_v2(path, &d->db, flags | SQLITE_OPEN_FULLMUTEX, NULL);
  if (rc == SQLITE_OK) sqlite3_busy_timeout(d->db, timeout > INT_MAX ? INT_MAX : (int)timeout);
  if (rc == SQLITE_OK && wal) rc = sqlite3_exec(d->db, "pragma journal_mode = wal", NULL, NULL, NULL);
  return rc & 0xff;
}

// The last failure's message, read before the connection's lock is given back.
const char *fsh_rt_sqlite_error(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  return d->error ? d->error : sqlite3_errmsg(d->db);
}

void fsh_rt_sqlite_retain(int64_t handle) {
  __atomic_add_fetch(&fsh_sqlite_db_of(handle)->refs, 1, __ATOMIC_RELAXED);
}

void fsh_rt_sqlite_release(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  if (__atomic_sub_fetch(&d->refs, 1, __ATOMIC_ACQ_REL) != 0) return;
  sqlite3_close_v2(d->db);
  pthread_mutex_destroy(&d->lock);
  free(d);
}

// Closes the connection for every holder. Statements still open keep SQLite's half alive until
// they are finalized, as sqlite3_close_v2 arranges, but run nothing more.
void fsh_rt_sqlite_close(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_db_of(handle);
  pthread_mutex_lock(&d->lock);
  sqlite3_close_v2(d->db);
  d->db = NULL;
  pthread_mutex_unlock(&d->lock);
}

int64_t fsh_rt_sqlite_statement(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_grow(NULL, sizeof *s);
  s->db = fsh_sqlite_db_of(handle);
  s->stmt = NULL;
  s->refs = 1;
  s->row = NULL;
  s->length = 0;
  s->cap = 0;
  fsh_rt_sqlite_retain(handle);
  return (int64_t)(intptr_t)s;
}

void fsh_rt_sqlite_statement_retain(int64_t handle) {
  __atomic_add_fetch(&fsh_sqlite_stmt_of(handle)->refs, 1, __ATOMIC_RELAXED);
}

void fsh_rt_sqlite_finalize(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  pthread_mutex_lock(&s->db->lock);
  sqlite3_finalize(s->stmt);
  s->stmt = NULL;
  pthread_mutex_unlock(&s->db->lock);
}

void fsh_rt_sqlite_statement_release(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (__atomic_sub_fetch(&s->refs, 1, __ATOMIC_ACQ_REL) != 0) return;
  // ponytail: a statement dropped unclosed while another task's statement runs on its connection
  // waits for that run on the thread dropping it; hand the finalize to the running job if a
  // program ever stalls there. One closed, or made for a single run, never waits.
  if (s->stmt) fsh_rt_sqlite_finalize(handle);
  free(s->row);
  fsh_rt_sqlite_release((int64_t)(intptr_t)s->db);
  free(s);
}

// Takes the connection for one statement's run, which fsh_rt_sqlite_unlock ends whether or not
// this refused it.
int64_t fsh_rt_sqlite_lock(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_stmt_of(handle)->db;
  pthread_mutex_lock(&d->lock);
  d->error = NULL;
  if (!d->db) {
    d->error = "the database is closed; open it again with Database.open";
    return SQLITE_MISUSE;
  }
  d->before = sqlite3_total_changes(d->db);
  return SQLITE_OK;
}

// Ends a run: a statement made for it alone is finalized (1), and any other reset (0), so that one
// stopped at its first row holds no lock on the database's file. An iteration between chunks keeps
// its place (2), and its read lock on the file with it.
void fsh_rt_sqlite_unlock(int64_t handle, int64_t finalize) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (finalize == 1) {
    sqlite3_finalize(s->stmt);
    s->stmt = NULL;
  } else if (finalize == 0 && s->stmt) sqlite3_reset(s->stmt);
  pthread_mutex_unlock(&s->db->lock);
}

int64_t fsh_rt_sqlite_prepare(int64_t handle, const char *sql, int64_t length) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  fsh_sqlite_db *d = s->db;
  if (length > INT_MAX) {
    d->error = "the SQL is longer than SQLite reads";
    return SQLITE_TOOBIG;
  }
  const char *tail = NULL;
  int rc = sqlite3_prepare_v2(d->db, sql, (int)length, &s->stmt, &tail);
  if (rc != SQLITE_OK) return rc & 0xff;
  if (!s->stmt) {
    d->error = "the SQL holds no statement";
    return SQLITE_ERROR;
  }
  // SQLite compiles the first statement and stops, so a second would be dropped unsaid. One that
  // doesn't compile is a second all the same: it may name a table the first has yet to make.
  sqlite3_stmt *second = NULL;
  rc = sqlite3_prepare_v2(d->db, tail, (int)(sql + length - tail), &second, NULL);
  if (rc == SQLITE_OK && !second) return SQLITE_OK;
  d->error = "the SQL holds more than one statement; run each with a call of its own";
  sqlite3_finalize(second);
  sqlite3_finalize(s->stmt);
  s->stmt = NULL;
  return SQLITE_ERROR;
}

// Runs every statement in sql, stopping at the first that fails, under the lock a run holds.
int64_t fsh_rt_sqlite_exec(int64_t handle, const char *sql) {
  return sqlite3_exec(fsh_sqlite_stmt_of(handle)->db->db, sql, NULL, NULL, NULL) & 0xff;
}

// Readies a statement kept from an earlier run for another, its parameters all NULL again.
int64_t fsh_rt_sqlite_reset(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  if (!s->stmt) {
    s->db->error = "the statement is closed; prepare it again";
    return SQLITE_MISUSE;
  }
  sqlite3_reset(s->stmt);
  sqlite3_clear_bindings(s->stmt);
  return SQLITE_OK;
}

int64_t fsh_rt_sqlite_parameters(int64_t handle) {
  return sqlite3_bind_parameter_count(fsh_sqlite_stmt_of(handle)->stmt);
}

// A parameter's name as the SQL writes it, ":id" or "$id", or "" for one written as ?.
const char *fsh_rt_sqlite_parameter_name(int64_t handle, int64_t at) {
  const char *name = sqlite3_bind_parameter_name(fsh_sqlite_stmt_of(handle)->stmt, (int)at);
  return name ? name : "";
}

int64_t fsh_rt_sqlite_bind_null(int64_t handle, int64_t at) {
  return sqlite3_bind_null(fsh_sqlite_stmt_of(handle)->stmt, (int)at) & 0xff;
}

int64_t fsh_rt_sqlite_bind_integer(int64_t handle, int64_t at, int64_t value) {
  return sqlite3_bind_int64(fsh_sqlite_stmt_of(handle)->stmt, (int)at, value) & 0xff;
}

int64_t fsh_rt_sqlite_bind_double(int64_t handle, int64_t at, double value) {
  return sqlite3_bind_double(fsh_sqlite_stmt_of(handle)->stmt, (int)at, value) & 0xff;
}

// SQLite copies the bytes, as the caller's last only as long as the call.
int64_t fsh_rt_sqlite_bind_text(int64_t handle, int64_t at, const char *text, int64_t length) {
  return sqlite3_bind_text64(fsh_sqlite_stmt_of(handle)->stmt, (int)at, text, (sqlite3_uint64)length, SQLITE_TRANSIENT, SQLITE_UTF8) & 0xff;
}

int64_t fsh_rt_sqlite_bind_blob(int64_t handle, int64_t at, const uint8_t *data, int64_t length) {
  return sqlite3_bind_blob64(fsh_sqlite_stmt_of(handle)->stmt, (int)at, data, (sqlite3_uint64)length, SQLITE_TRANSIENT) & 0xff;
}

// SQLITE_ROW at a row, SQLITE_DONE past the last, or what went wrong.
int64_t fsh_rt_sqlite_step(int64_t handle) {
  return sqlite3_step(fsh_sqlite_stmt_of(handle)->stmt) & 0xff;
}

static void fsh_sqlite_put(fsh_sqlite_stmt *s, const char *bytes, size_t n) {
  if (s->length + n > s->cap) {
    s->cap = (s->length + n) * 2;
    s->row = fsh_sqlite_grow(s->row, s->cap);
  }
  memcpy(s->row + s->length, bytes, n);
  s->length += n;
}

static void fsh_sqlite_put_text(fsh_sqlite_stmt *s, const unsigned char *text, size_t n) {
  fsh_sqlite_put(s, "\"", 1);
  for (size_t i = 0; i < n; i++) {
    unsigned char c = text[i];
    char escaped[8];
    if (c == '"' || c == '\\') {
      escaped[0] = '\\';
      escaped[1] = (char)c;
      fsh_sqlite_put(s, escaped, 2);
    } else if (c < 0x20) fsh_sqlite_put(s, escaped, (size_t)snprintf(escaped, sizeof escaped, "\\u%04x", c));
    else fsh_sqlite_put(s, (const char *)&c, 1);
  }
  fsh_sqlite_put(s, "\"", 1);
}

// The row the statement is at as a JSON object keyed by column name: an INTEGER and a REAL as
// numbers, TEXT as a string, a BLOB as an array of its bytes and NULL as null. The text is the
// statement's, good until its next row.
const char *fsh_rt_sqlite_row(int64_t handle) {
  fsh_sqlite_stmt *s = fsh_sqlite_stmt_of(handle);
  char number[32];
  s->length = 0;
  fsh_sqlite_put(s, "{", 1);
  int columns = sqlite3_column_count(s->stmt);
  for (int i = 0; i < columns; i++) {
    if (i > 0) fsh_sqlite_put(s, ",", 1);
    const char *name = sqlite3_column_name(s->stmt, i);
    if (!name) name = "";
    fsh_sqlite_put_text(s, (const unsigned char *)name, strlen(name));
    fsh_sqlite_put(s, ":", 1);
    switch (sqlite3_column_type(s->stmt, i)) {
      case SQLITE_INTEGER:
        fsh_sqlite_put(s, number, (size_t)snprintf(number, sizeof number, "%lld", (long long)sqlite3_column_int64(s->stmt, i)));
        break;
      case SQLITE_FLOAT: {
        double value = sqlite3_column_double(s->stmt, i);
        // JSON has no infinity, so one is written as a number past any f64, which reads back as it.
        if (value - value != 0) fsh_sqlite_put(s, value > 0 ? "1e999" : "-1e999", value > 0 ? 5 : 6);
        else fsh_sqlite_put(s, number, (size_t)snprintf(number, sizeof number, "%.17g", value));
        break;
      }
      case SQLITE_TEXT: {
        const unsigned char *text = sqlite3_column_text(s->stmt, i);
        fsh_sqlite_put_text(s, text, (size_t)sqlite3_column_bytes(s->stmt, i));
        break;
      }
      case SQLITE_BLOB: {
        const uint8_t *data = sqlite3_column_blob(s->stmt, i);
        int length = sqlite3_column_bytes(s->stmt, i);
        fsh_sqlite_put(s, "[", 1);
        for (int b = 0; b < length; b++) fsh_sqlite_put(s, number, (size_t)snprintf(number, sizeof number, b > 0 ? ",%d" : "%d", data[b]));
        fsh_sqlite_put(s, "]", 1);
        break;
      }
      default:
        fsh_sqlite_put(s, "null", 4);
    }
  }
  // The NUL after the brace goes in with it, as Fish reads the row as a C string.
  fsh_sqlite_put(s, "}", 2);
  return s->row;
}

// How many rows the run inserted, updated or deleted: SQLite keeps the last such statement's
// count, so a run that changed nothing is told apart by the connection's total.
// ponytail: SQLite's int counts, which wrap past 2^31 rows; sqlite3_changes64 once every
// system SQLite is 3.37 or newer.
int64_t fsh_rt_sqlite_changes(int64_t handle) {
  fsh_sqlite_db *d = fsh_sqlite_stmt_of(handle)->db;
  return sqlite3_total_changes(d->db) == d->before ? 0 : sqlite3_changes(d->db);
}

int64_t fsh_rt_sqlite_last_insert_rowid(int64_t handle) {
  return sqlite3_last_insert_rowid(fsh_sqlite_stmt_of(handle)->db->db);
}
`;

// Unicode normalization, compiled apart and linked only into a program that normalizes: its
// tables are most of its size.
export const UNICODE_NATIVE = String.raw`
#include <stdint.h>
#include <string.h>
` + UNICODE_TABLES + String.raw`
// Unicode normalization and grapheme clusters, over the tables scripts/unicode.fsh generates.
// Strings arrive and leave through the runtime's own functions, so this unit, linked only into
// programs that call it, knows nothing of a string's layout.
typedef struct fsh_str fsh_str;
void *fsh_rt_alloc(int64_t size);
void fsh_rt_free(void *p);
uint32_t *fsh_rt_str_points(fsh_str *s, int64_t *n);
fsh_str *fsh_rt_str_from_points(const uint32_t *points, int64_t n, const char *where);
typedef struct { char *data; int64_t length; int64_t capacity; } fsh_array;
void fsh_rt_array_reserve(fsh_array *a, int64_t size);

// A table's row for c, by binary search on its first column (and for ranges, its second).
static const uint32_t *fsh_uni_find(const uint32_t *rows, int64_t n, int64_t width, uint32_t c, int ranged) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    const uint32_t *row = rows + mid * width;
    if (c < row[0]) hi = mid - 1;
    else if (c > row[ranged ? 1 : 0]) lo = mid + 1;
    else return row;
  }
  return NULL;
}

#define FSH_UNI_ROWS(t) ((int64_t)(sizeof t / sizeof t[0]))

static uint32_t fsh_uni_class(uint32_t c) {
  const uint32_t *row = fsh_uni_find(&fsh_uni_ccc[0][0], FSH_UNI_ROWS(fsh_uni_ccc), 3, c, 1);
  return row ? row[2] : 0;
}

// Hangul syllables decompose and compose by arithmetic, as Unicode's chapter 3 sets out.
enum { FSH_S = 0xAC00, FSH_L = 0x1100, FSH_V = 0x1161, FSH_T = 0x11A7, FSH_LN = 19, FSH_VN = 21, FSH_TN = 28, FSH_SN = 19 * 21 * 28 };

typedef struct { uint32_t *at; int64_t n, cap; } fsh_uni_points;

static void fsh_uni_put(fsh_uni_points *p, uint32_t c) {
  if (p->n == p->cap) {
    p->cap = p->cap ? p->cap * 2 : 16;
    uint32_t *grown = fsh_rt_alloc(p->cap * (int64_t)sizeof(uint32_t));
    if (p->n) memcpy(grown, p->at, p->n * sizeof(uint32_t));
    fsh_rt_free(p->at);
    p->at = grown;
  }
  p->at[p->n++] = c;
}

static void fsh_uni_decompose(fsh_uni_points *out, uint32_t c, int compat) {
  if (c >= FSH_S && c < FSH_S + FSH_SN) {
    uint32_t s = c - FSH_S;
    fsh_uni_put(out, FSH_L + s / (FSH_VN * FSH_TN));
    fsh_uni_put(out, FSH_V + s % (FSH_VN * FSH_TN) / FSH_TN);
    if (s % FSH_TN) fsh_uni_put(out, FSH_T + s % FSH_TN);
    return;
  }
  const uint32_t *row = compat ? fsh_uni_find(&fsh_uni_nfkd[0][0], FSH_UNI_ROWS(fsh_uni_nfkd), 2, c, 0) : fsh_uni_find(&fsh_uni_nfd[0][0], FSH_UNI_ROWS(fsh_uni_nfd), 2, c, 0);
  if (!row) return fsh_uni_put(out, c);
  for (uint32_t i = 0; i < row[1] >> 24; i++) fsh_uni_put(out, fsh_uni_pool[(row[1] & 0xFFFFFF) + i]);
}

// The primary composite of a and b, or 0.
static uint32_t fsh_uni_compose_pair(uint32_t a, uint32_t b) {
  if (a >= FSH_L && a < FSH_L + FSH_LN && b >= FSH_V && b < FSH_V + FSH_VN) return FSH_S + ((a - FSH_L) * FSH_VN + (b - FSH_V)) * FSH_TN;
  if (a >= FSH_S && a < FSH_S + FSH_SN && (a - FSH_S) % FSH_TN == 0 && b > FSH_T && b < FSH_T + FSH_TN) return a + (b - FSH_T);
  int64_t lo = 0, hi = FSH_UNI_ROWS(fsh_uni_compose) - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    const uint32_t *row = fsh_uni_compose[mid];
    if (a < row[0] || (a == row[0] && b < row[1])) hi = mid - 1;
    else if (a > row[0] || b > row[1]) lo = mid + 1;
    else return row[2];
  }
  return 0;
}

// form: 0 NFC, 1 NFD, 2 NFKC, 3 NFKD.
static void fsh_uni_normalized(fsh_uni_points *out, const uint32_t *in, int64_t n, int32_t form) {
  int compat = form >= 2, compose = form % 2 == 0;
  for (int64_t i = 0; i < n; i++) fsh_uni_decompose(out, in[i], compat);
  // Canonical ordering: each run of non-starters sorted by class, stably.
  for (int64_t i = 1; i < out->n; i++) {
    uint32_t c = out->at[i], k = fsh_uni_class(c);
    if (k == 0) continue;
    int64_t j = i;
    while (j > 0) {
      uint32_t before = fsh_uni_class(out->at[j - 1]);
      if (before == 0 || before <= k) break;
      out->at[j] = out->at[j - 1];
      j--;
    }
    out->at[j] = c;
  }
  if (!compose || out->n == 0) return;
  int64_t starter = 0, kept = 1;
  uint32_t last = fsh_uni_class(out->at[0]) ? 256 : 0;
  for (int64_t i = 1; i < out->n; i++) {
    uint32_t c = out->at[i], k = fsh_uni_class(c);
    uint32_t made = fsh_uni_compose_pair(out->at[starter], c);
    if (made && (last < k || last == 0)) {
      out->at[starter] = made;
      continue;
    }
    if (k == 0) starter = kept;
    last = k;
    out->at[kept++] = c;
  }
  out->n = kept;
}

// String.prototype.normalize in the form the runtime has already read.
fsh_str *fsh_uni_normalize(fsh_str *s, int32_t form) {
  int64_t n;
  uint32_t *in = fsh_rt_str_points(s, &n);
  fsh_uni_points out = { NULL, 0, 0 };
  fsh_uni_normalized(&out, in, n, form);
  fsh_str *made = fsh_rt_str_from_points(out.at, out.n, "");
  fsh_rt_free(in);
  fsh_rt_free(out.at);
  return made;
}


// Grapheme cluster boundaries, by UAX #29's rules. A code point's row holds its
// Grapheme_Cluster_Break value in its low four bits, Extended_Pictographic in bit 4, and its
// Indic_Conjunct_Break (1 Consonant, 2 Extend, 3 Linker) in bits 5 and 6.
enum { FSH_G_CR = 1, FSH_G_LF, FSH_G_CONTROL, FSH_G_EXTEND, FSH_G_ZWJ, FSH_G_RI, FSH_G_PREPEND, FSH_G_SPACING, FSH_G_L, FSH_G_V, FSH_G_T, FSH_G_LV, FSH_G_LVT };

static uint32_t fsh_uni_break(uint32_t c) {
  const uint32_t *row = fsh_uni_find(&fsh_uni_breaks[0][0], FSH_UNI_ROWS(fsh_uni_breaks), 3, c, 1);
  return row ? row[2] : 0;
}

// What the code points before a position say about a boundary there: how many regional
// indicators end them, whether they end in an emoji's Extend* ZWJ (2) or the emoji and Extend*
// (1), and whether they end in a conjunct's consonant then Extend and Linker with a Linker (2) or
// without one yet (1).
typedef struct { int64_t ri; int emoji, conjunct; } fsh_uni_run;

static void fsh_uni_after(fsh_uni_run *r, uint32_t p) {
  uint32_t g = p & 15, incb = p >> 5 & 3;
  r->ri = g == FSH_G_RI ? r->ri + 1 : 0;
  r->emoji = p & 16 ? 1 : g == FSH_G_EXTEND && r->emoji == 1 ? 1 : g == FSH_G_ZWJ && r->emoji == 1 ? 2 : 0;
  r->conjunct = incb == 1 ? 1 : incb == 3 && r->conjunct ? 2 : incb == 2 && r->conjunct ? r->conjunct : 0;
}

// Whether a cluster boundary falls between a code point with properties a and the next, b.
static int fsh_uni_boundary(uint32_t a, uint32_t b, const fsh_uni_run *r) {
  uint32_t x = a & 15, y = b & 15;
  if (x == FSH_G_CR && y == FSH_G_LF) return 0;
  if (x == FSH_G_CR || x == FSH_G_LF || x == FSH_G_CONTROL || y == FSH_G_CR || y == FSH_G_LF || y == FSH_G_CONTROL) return 1;
  if (x == FSH_G_L && (y == FSH_G_L || y == FSH_G_V || y == FSH_G_LV || y == FSH_G_LVT)) return 0;
  if ((x == FSH_G_LV || x == FSH_G_V) && (y == FSH_G_V || y == FSH_G_T)) return 0;
  if ((x == FSH_G_LVT || x == FSH_G_T) && y == FSH_G_T) return 0;
  if (y == FSH_G_EXTEND || y == FSH_G_ZWJ || y == FSH_G_SPACING || x == FSH_G_PREPEND) return 0;
  if ((b >> 5 & 3) == 1 && r->conjunct == 2) return 0;
  if (b & 16 && r->emoji == 2) return 0;
  if (x == FSH_G_RI && y == FSH_G_RI && r->ri % 2 == 1) return 0;
  return 1;
}

// The clusters of points[0..n), each as its start; the caller frees what is returned.
static int64_t *fsh_uni_clusters(const uint32_t *points, int64_t n, int64_t *count) {
  int64_t *starts = fsh_rt_alloc((n + 1) * (int64_t)sizeof(int64_t));
  int64_t k = 0;
  fsh_uni_run run = { 0, 0, 0 };
  uint32_t before = 0;
  for (int64_t i = 0; i < n; i++) {
    uint32_t p = fsh_uni_break(points[i]);
    if (i == 0 || fsh_uni_boundary(before, p, &run)) starts[k++] = i;
    fsh_uni_after(&run, p);
    before = p;
  }
  *count = k;
  return starts;
}

// graphemes(): the string's extended grapheme clusters, each made a string, into out.
void fsh_uni_graphemes(fsh_array *out, fsh_str *s) {
  out->data = NULL;
  out->length = out->capacity = 0;
  int64_t n, k;
  uint32_t *points = fsh_rt_str_points(s, &n);
  int64_t *starts = fsh_uni_clusters(points, n, &k);
  starts[k] = n;
  for (int64_t i = 0; i < k; i++) {
    fsh_rt_array_reserve(out, (int64_t)sizeof(fsh_str *));
    ((fsh_str **)out->data)[out->length++] = fsh_rt_str_from_points(points + starts[i], starts[i + 1] - starts[i], NULL);
  }
  fsh_rt_free(starts);
  fsh_rt_free(points);
}
`;
