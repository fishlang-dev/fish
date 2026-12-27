// `fishc sandbox --learn`'s recorder, preloaded into the program it runs (DYLD_INSERT_LIBRARIES on
// macOS, LD_PRELOAD on Linux): each file opened, connection made, address bound and program run is
// appended as a line to the file FISH_SANDBOX_LEARN names, for fishc to read the capabilities from.
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

// Set while a line is written, so the recorder's own open, which LD_PRELOAD sends back here, isn't
// recorded.
static __thread int fsh_learn_busy;

static void fsh_learn_note(const char *kind, const char *what) {
  const char *path = getenv("FISH_SANDBOX_LEARN");
  if (path == NULL || path[0] == '\0' || fsh_learn_busy) return;
  fsh_learn_busy = 1;
  int saved = errno;
  char line[4200];
  int n = snprintf(line, sizeof line, "%s %s\n", kind, what == NULL ? "" : what);
  if (n > (int)sizeof line - 1) n = (int)sizeof line - 1;
  // O_APPEND keeps lines from threads and child processes whole.
  int fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0600);
  if (fd >= 0) {
    ssize_t ignored = write(fd, line, (size_t)n);
    (void)ignored;
    close(fd);
  }
  errno = saved;
  fsh_learn_busy = 0;
}

static void fsh_learn_open(const char *path, int flags) {
  // A directory opened only to look entries up in is neither read nor written.
#if defined(O_PATH)
  if (flags & O_PATH) return;
#elif defined(O_EXEC)
  if (flags & O_EXEC) return;
#endif
  fsh_learn_note((flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC | O_APPEND)) ? "write" : "read", path);
}

static void fsh_learn_address(const char *kind, const struct sockaddr *addr) {
  fsh_learn_note(kind, addr != NULL && addr->sa_family == AF_UNIX ? "unix" : "inet");
}

#ifdef __APPLE__
// dyld's interposing: calls from every other image go to these, and theirs to the originals.
static int fsh_learn_open_i(const char *path, int flags, ...) {
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  fsh_learn_open(path, flags);
  return open(path, flags, mode);
}

static int fsh_learn_openat_i(int dir, const char *path, int flags, ...) {
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  fsh_learn_open(path, flags);
  return openat(dir, path, flags, mode);
}

static int fsh_learn_connect_i(int fd, const struct sockaddr *addr, socklen_t len) {
  fsh_learn_address("connect", addr);
  return connect(fd, addr, len);
}

static int fsh_learn_bind_i(int fd, const struct sockaddr *addr, socklen_t len) {
  fsh_learn_address("bind", addr);
  return bind(fd, addr, len);
}

static int fsh_learn_spawn_i(pid_t *pid, const char *path, const posix_spawn_file_actions_t *actions, const posix_spawnattr_t *attrs, char *const argv[], char *const envp[]) {
  fsh_learn_note("spawn", path);
  return posix_spawn(pid, path, actions, attrs, argv, envp);
}

static int fsh_learn_spawnp_i(pid_t *pid, const char *file, const posix_spawn_file_actions_t *actions, const posix_spawnattr_t *attrs, char *const argv[], char *const envp[]) {
  fsh_learn_note("spawn", file);
  return posix_spawnp(pid, file, actions, attrs, argv, envp);
}

static int fsh_learn_execve_i(const char *path, char *const argv[], char *const envp[]) {
  fsh_learn_note("spawn", path);
  return execve(path, argv, envp);
}

static pid_t fsh_learn_fork_i(void) {
  fsh_learn_note("spawn", "fork");
  return fork();
}

#define FSH_INTERPOSE(replacement, original) \
  __attribute__((used)) static const struct { const void *r; const void *o; } fsh_interpose_##original \
  __attribute__((section("__DATA,__interpose"))) = { (const void *)(replacement), (const void *)(original) }

FSH_INTERPOSE(fsh_learn_open_i, open);
FSH_INTERPOSE(fsh_learn_openat_i, openat);
FSH_INTERPOSE(fsh_learn_connect_i, connect);
FSH_INTERPOSE(fsh_learn_bind_i, bind);
FSH_INTERPOSE(fsh_learn_spawn_i, posix_spawn);
FSH_INTERPOSE(fsh_learn_spawnp_i, posix_spawnp);
FSH_INTERPOSE(fsh_learn_execve_i, execve);
FSH_INTERPOSE(fsh_learn_fork_i, fork);
#else
// LD_PRELOAD: these take the libc names, and reach libc's through RTLD_NEXT.
#define FSH_NEXT(type, name) static type real = NULL; if (real == NULL) real = (type)dlsym(RTLD_NEXT, name)

int open(const char *path, int flags, ...) {
  FSH_NEXT(int (*)(const char *, int, ...), "open");
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  fsh_learn_open(path, flags);
  return real(path, flags, mode);
}

int open64(const char *path, int flags, ...) {
  FSH_NEXT(int (*)(const char *, int, ...), "open64");
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  fsh_learn_open(path, flags);
  return real(path, flags, mode);
}

int openat(int dir, const char *path, int flags, ...) {
  FSH_NEXT(int (*)(int, const char *, int, ...), "openat");
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  fsh_learn_open(path, flags);
  return real(dir, path, flags, mode);
}

int connect(int fd, const struct sockaddr *addr, socklen_t len) {
  FSH_NEXT(int (*)(int, const struct sockaddr *, socklen_t), "connect");
  fsh_learn_address("connect", addr);
  return real(fd, addr, len);
}

int bind(int fd, const struct sockaddr *addr, socklen_t len) {
  FSH_NEXT(int (*)(int, const struct sockaddr *, socklen_t), "bind");
  fsh_learn_address("bind", addr);
  return real(fd, addr, len);
}

int posix_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *actions, const posix_spawnattr_t *attrs, char *const argv[], char *const envp[]) {
  FSH_NEXT(int (*)(pid_t *, const char *, const posix_spawn_file_actions_t *, const posix_spawnattr_t *, char *const[], char *const[]), "posix_spawn");
  fsh_learn_note("spawn", path);
  return real(pid, path, actions, attrs, argv, envp);
}

int posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *actions, const posix_spawnattr_t *attrs, char *const argv[], char *const envp[]) {
  FSH_NEXT(int (*)(pid_t *, const char *, const posix_spawn_file_actions_t *, const posix_spawnattr_t *, char *const[], char *const[]), "posix_spawnp");
  fsh_learn_note("spawn", file);
  return real(pid, file, actions, attrs, argv, envp);
}

int execve(const char *path, char *const argv[], char *const envp[]) {
  FSH_NEXT(int (*)(const char *, char *const[], char *const[]), "execve");
  fsh_learn_note("spawn", path);
  return real(path, argv, envp);
}

pid_t fork(void) {
  FSH_NEXT(pid_t (*)(void), "fork");
  fsh_learn_note("spawn", "fork");
  return real();
}
#endif
