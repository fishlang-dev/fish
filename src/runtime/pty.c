// Pseudo-terminal (PTY) support for std:pty on macOS and Linux.
// Master descriptors are opened non-blocking and close-on-exec, registered with the shared
// kqueue/epoll reactor for readiness wakeups so waiting reads and writes hold no blocking-pool
// threads, and closed atomically on close or drop. Children run in their own session and process
// group (setsid + TIOCSCTTY) so kill targets the child's process group.

#if defined(_WIN32) || defined(__wasi__)

int64_t fsh_rt_pty_open(
    const char *command,
    const char *args_buf,
    int64_t args_len,
    int64_t argc,
    const char *cwd,
    const char *env_buf,
    int64_t env_len,
    int64_t envc,
    int32_t use_env,
    int64_t cols,
    int64_t rows,
    void *read_ch_slot,
    void *write_ch_slot,
    int64_t *out_pid,
    char *err_buf,
    int64_t err_cap) {
  (void)command;
  (void)args_buf;
  (void)args_len;
  (void)argc;
  (void)cwd;
  (void)env_buf;
  (void)env_len;
  (void)envc;
  (void)use_env;
  (void)cols;
  (void)rows;
  (void)read_ch_slot;
  (void)write_ch_slot;
  if (out_pid) *out_pid = 0;
  if (err_buf && err_cap > 0) {
#ifdef _WIN32
    snprintf(err_buf, (size_t)err_cap, "std:pty is not supported on Windows");
#else
    snprintf(err_buf, (size_t)err_cap, "std:pty is not supported on this platform");
#endif
  }
  return 0;
}

int64_t fsh_rt_pty_read(int64_t handle, uint8_t *buf, int64_t cap) {
  (void)handle;
  (void)buf;
  (void)cap;
  return -(1000 + ENOSYS);
}

int64_t fsh_rt_pty_write(int64_t handle, const uint8_t *data, int64_t len) {
  (void)handle;
  (void)data;
  (void)len;
  return -(1000 + ENOSYS);
}

int64_t fsh_rt_pty_resize(int64_t handle, int64_t cols, int64_t rows) {
  (void)handle;
  (void)cols;
  (void)rows;
  return ENOSYS;
}

int64_t fsh_rt_pty_kill(int64_t handle, int64_t sig) {
  (void)handle;
  (void)sig;
  return ENOSYS;
}

int32_t fsh_rt_pty_try_wait(int64_t handle, int64_t *out_code, int64_t *out_signal) {
  (void)handle;
  if (out_code) *out_code = -1;
  if (out_signal) *out_signal = 0;
  return 1;
}

void fsh_rt_pty_close(int64_t handle) {
  (void)handle;
}

void fsh_rt_pty_release(int64_t handle) {
  (void)handle;
}

#else

typedef struct {
  int64_t refs;
  pthread_mutex_t lock;
  int master_fd;
  pid_t pid;
  int32_t exited;
  int64_t exit_code;
  int64_t exit_signal;
  fsh_channel *read_wake;
  fsh_channel *write_wake;
} fsh_pty;

static pthread_mutex_t fsh_pty_ptsname_lock = PTHREAD_MUTEX_INITIALIZER;

static void fsh_pty_retain(fsh_pty *pty) {
  if (pty) __atomic_fetch_add(&pty->refs, 1, __ATOMIC_RELAXED);
}

static void fsh_pty_release(fsh_pty *pty) {
  if (!pty || __atomic_sub_fetch(&pty->refs, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (!pty->exited && pty->pid > 0) {
    if (waitpid(pty->pid, NULL, WNOHANG) == 0) fsh_reap_add(pty->pid);
  }
  if (pty->read_wake) fsh_rt_channel_release(pty->read_wake);
  if (pty->write_wake) fsh_rt_channel_release(pty->write_wake);
  pthread_mutex_destroy(&pty->lock);
  fsh_rt_free(pty);
}

static void fsh_pty_on_io(void *ctx, int32_t readable, int32_t writable, int32_t closing) {
  fsh_pty *pty = (fsh_pty *)ctx;
  int64_t one = 1;
  if ((readable || closing) && pty->read_wake) {
    fsh_rt_channel_try_send(pty->read_wake, &one);
  }
  if ((writable || closing) && pty->write_wake) {
    fsh_rt_channel_try_send(pty->write_wake, &one);
  }
  fsh_pty_release(pty);
}

static void fsh_pty_set_err(char *err_buf, int64_t err_cap, const char *syscall, int errnum) {
  if (!err_buf || err_cap <= 0) return;
  char code[32], text[200];
  fsh_errno_words(errnum, code, sizeof code, text, sizeof text);
  snprintf(err_buf, (size_t)err_cap, "%s: %s, %s", code, text, syscall);
}

static char **fsh_pty_unpack_strings(const char *buf, int64_t len, int64_t count, const char *prefix) {
  if (count < 0) return NULL;
  int64_t extra = prefix ? 1 : 0;
  char **list = fsh_xcalloc((size_t)(count + extra + 1), sizeof(char *));
  if (prefix) list[0] = (char *)prefix;
  int64_t pos = 0;
  for (int64_t i = 0; i < count; i++) {
    if (pos >= len) {
      free(list);
      return NULL;
    }
    list[i + extra] = (char *)(buf + pos);
    const char *nul = (const char *)memchr(buf + pos, '\0', (size_t)(len - pos));
    if (!nul) {
      free(list);
      return NULL;
    }
    pos = (int64_t)(nul - buf) + 1;
  }
  list[count + extra] = NULL;
  return list;
}

static int fsh_pty_open_master(char *slave_path, size_t slave_cap, int *out_err) {
  int master = -1;
#ifdef __linux__
  master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
  if (master < 0 && errno == EINVAL) master = posix_openpt(O_RDWR | O_NOCTTY);
#else
  master = posix_openpt(O_RDWR | O_NOCTTY);
#endif
  if (master < 0) {
    *out_err = errno;
    return -1;
  }
  if (fcntl(master, F_SETFD, FD_CLOEXEC) < 0) {
    *out_err = errno;
    close(master);
    return -1;
  }
  int flags = fcntl(master, F_GETFL);
  if (flags < 0 || fcntl(master, F_SETFL, flags | O_NONBLOCK) < 0) {
    *out_err = errno;
    close(master);
    return -1;
  }
#ifdef F_SETNOSIGPIPE
  fcntl(master, F_SETNOSIGPIPE, 1);
#endif
  if (grantpt(master) != 0 || unlockpt(master) != 0) {
    *out_err = errno;
    close(master);
    return -1;
  }
#ifdef __linux__
  int rc = ptsname_r(master, slave_path, slave_cap);
  if (rc != 0) {
    *out_err = rc > 0 ? rc : errno;
    close(master);
    return -1;
  }
#else
  pthread_mutex_lock(&fsh_pty_ptsname_lock);
  const char *name = ptsname(master);
  if (!name) {
    *out_err = errno;
    pthread_mutex_unlock(&fsh_pty_ptsname_lock);
    close(master);
    return -1;
  }
  size_t n = strlen(name);
  if (n + 1 > slave_cap) {
    *out_err = ENAMETOOLONG;
    pthread_mutex_unlock(&fsh_pty_ptsname_lock);
    close(master);
    return -1;
  }
  memcpy(slave_path, name, n + 1);
  pthread_mutex_unlock(&fsh_pty_ptsname_lock);
#endif
  return master;
}

int64_t fsh_rt_pty_open(
    const char *command,
    const char *args_buf,
    int64_t args_len,
    int64_t argc,
    const char *cwd,
    const char *env_buf,
    int64_t env_len,
    int64_t envc,
    int32_t use_env,
    int64_t cols,
    int64_t rows,
    void *read_ch_slot,
    void *write_ch_slot,
    int64_t *out_pid,
    char *err_buf,
    int64_t err_cap) {
  if (out_pid) *out_pid = 0;
  if (!command || !command[0] || !read_ch_slot || !write_ch_slot) {
    fsh_pty_set_err(err_buf, err_cap, "openPty", EINVAL);
    return 0;
  }
  if (cols <= 0) cols = 80;
  if (rows <= 0) rows = 24;
  if (cols > 65535 || rows > 65535) {
    fsh_pty_set_err(err_buf, err_cap, "openPty", EINVAL);
    return 0;
  }

  char **c_argv = fsh_pty_unpack_strings(args_buf ? args_buf : "", args_len, argc, command);
  if (!c_argv) {
    fsh_pty_set_err(err_buf, err_cap, "openPty", EINVAL);
    return 0;
  }
  char **c_envp = NULL;
  if (use_env) {
    c_envp = fsh_pty_unpack_strings(env_buf ? env_buf : "", env_len, envc, NULL);
    if (!c_envp) {
      free(c_argv);
      fsh_pty_set_err(err_buf, err_cap, "openPty", EINVAL);
      return 0;
    }
  }

  char slave_path[256];
  int open_err = 0;
  int master = fsh_pty_open_master(slave_path, sizeof slave_path, &open_err);
  if (master < 0) {
    free(c_argv);
    free(c_envp);
    fsh_pty_set_err(err_buf, err_cap, "posix_openpt", open_err);
    return 0;
  }

  struct winsize ws;
  memset(&ws, 0, sizeof ws);
  ws.ws_col = (unsigned short)cols;
  ws.ws_row = (unsigned short)rows;
  (void)ioctl(master, TIOCSWINSZ, &ws);

  int report[2];
  if (fsh_pipe(report) != 0) {
    int err = errno;
    close(master);
    free(c_argv);
    free(c_envp);
    fsh_pty_set_err(err_buf, err_cap, "pipe", err);
    return 0;
  }

  // Hold fsh_env_hold across getenv and fork so another thread cannot mutate environ mid-fork.
  fsh_env_hold();
  const char *env_path = getenv("PATH");
  char *search_path = strdup(env_path ? env_path : "/usr/bin:/bin");
  if (!search_path) {
    fsh_env_release();
    close(report[0]);
    close(report[1]);
    close(master);
    free(c_argv);
    free(c_envp);
    fsh_pty_set_err(err_buf, err_cap, "openPty", ENOMEM);
    return 0;
  }

  pid_t child = fork();
  if (child < 0) {
    int err = errno;
    fsh_env_release();
    free(search_path);
    close(report[0]);
    close(report[1]);
    close(master);
    free(c_argv);
    free(c_envp);
    fsh_pty_set_err(err_buf, err_cap, "fork", err);
    return 0;
  }

  if (child == 0) {
    close(report[0]);
    close(master);

    signal(SIGPIPE, SIG_DFL);
    if (setsid() < 0) goto child_failed;

    int slave = open(slave_path, O_RDWR | O_NOCTTY);
    if (slave < 0) goto child_failed;
    if (ioctl(slave, TIOCSCTTY, 0) < 0) {
      close(slave);
      goto child_failed;
    }
    (void)ioctl(slave, TIOCSWINSZ, &ws);
    if (dup2(slave, 0) < 0 || dup2(slave, 1) < 0 || dup2(slave, 2) < 0) {
      close(slave);
      goto child_failed;
    }
    if (slave > 2) close(slave);

    // Close any inherited descriptors beyond stdio other than the error pipe.
    long top = sysconf(_SC_OPEN_MAX);
    if (top <= 0 || top > 4096) top = 4096;
    for (int fd = 3; fd < (int)top; fd++) {
      if (fd != report[1]) close(fd);
    }

    if (cwd && cwd[0] && chdir(cwd) != 0) goto child_failed;

    if (use_env) {
#ifdef __APPLE__
      extern char **environ;
      environ = c_envp;
      execvP(command, search_path, c_argv);
#else
      execvpe(command, c_argv, c_envp);
#endif
    } else {
      execvp(command, c_argv);
    }

  child_failed:;
    int err = errno ? errno : ENOENT;
    (void)!write(report[1], &err, sizeof err);
    _exit(127);
  }

  fsh_env_release();
  free(search_path);
  free(c_argv);
  free(c_envp);
  close(report[1]);

  int child_err = 0;
  ssize_t got = 0;
  while ((got = read(report[0], &child_err, sizeof child_err)) < 0 && errno == EINTR) {}
  close(report[0]);

  if (got == (ssize_t)sizeof child_err) {
    while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
    close(master);
    fsh_pty_set_err(err_buf, err_cap, "exec", child_err);
    return 0;
  }

  fsh_channel *read_ch = *(fsh_channel **)read_ch_slot;
  fsh_channel *write_ch = *(fsh_channel **)write_ch_slot;
  fsh_rt_block_retain(&read_ch->count);
  fsh_rt_block_retain(&write_ch->count);

  fsh_pty *pty = fsh_rt_alloc(sizeof(fsh_pty));
  pty->refs = 1;
  pthread_mutex_init(&pty->lock, NULL);
  pty->master_fd = master;
  pty->pid = child;
  pty->exited = 0;
  pty->exit_code = -1;
  pty->exit_signal = 0;
  pty->read_wake = read_ch;
  pty->write_wake = write_ch;

  if (out_pid) *out_pid = (int64_t)child;
  return (int64_t)(intptr_t)pty;
}

int64_t fsh_rt_pty_read(int64_t handle, uint8_t *buf, int64_t cap) {
  if (!handle || !buf || cap <= 0) return 0;
  fsh_pty *pty = (fsh_pty *)(intptr_t)handle;

  // Hold pty->lock across the non-blocking read and reactor arming so fsh_rt_pty_close cannot
  // close and reuse master_fd between read() and fsh_io_wait_cb().
  pthread_mutex_lock(&pty->lock);
  int fd = pty->master_fd;
  if (fd < 0) {
    pthread_mutex_unlock(&pty->lock);
    return 0;
  }

  int64_t result = 0;
  for (;;) {
    ssize_t n = read(fd, buf, (size_t)cap);
    if (n > 0) {
      result = (int64_t)n;
      break;
    }
    if (n == 0) {
      result = 0;
      break;
    }
    if (errno == EINTR) continue;
    // Linux (and occasionally macOS) reports EIO on the master once all slave descriptors close.
    if (errno == EIO) {
      result = 0;
      break;
    }
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (fsh_ended || fsh_poller < 0) {
        result = 0;
        break;
      }
      fsh_pty_retain(pty);
      if (!fsh_io_wait_cb(fd, 0, fsh_pty_on_io, pty)) fsh_pty_release(pty);
      result = -1;
      break;
    }
    result = -(1000 + (int64_t)errno);
    break;
  }
  pthread_mutex_unlock(&pty->lock);
  return result;
}

int64_t fsh_rt_pty_write(int64_t handle, const uint8_t *data, int64_t len) {
  if (!handle || len <= 0) return 0;
  if (!data) return -(1000 + EINVAL);
  fsh_pty *pty = (fsh_pty *)(intptr_t)handle;

  sigset_t pipe_only, before, pending;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &pipe_only, &before);

  // Hold pty->lock across the non-blocking write and reactor arming so fsh_rt_pty_close cannot
  // close and reuse master_fd between write() and fsh_io_wait_cb().
  pthread_mutex_lock(&pty->lock);
  int fd = pty->master_fd;
  int64_t result = 0;
  if (fd < 0) {
    result = -(1000 + EBADF);
  } else {
    for (;;) {
      ssize_t n = write(fd, data, (size_t)len);
      if (n >= 0) {
        result = (int64_t)n;
        break;
      }
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) {
        if (fsh_ended || fsh_poller < 0) {
          result = -(1000 + EBADF);
          break;
        }
        fsh_pty_retain(pty);
        if (!fsh_io_wait_cb(fd, 1, fsh_pty_on_io, pty)) fsh_pty_release(pty);
        result = -1;
        break;
      }
      result = -(1000 + (int64_t)errno);
      break;
    }
  }
  pthread_mutex_unlock(&pty->lock);

  sigpending(&pending);
  if (sigismember(&pending, SIGPIPE)) {
    int taken = 0;
    sigwait(&pipe_only, &taken);
  }
  pthread_sigmask(SIG_SETMASK, &before, NULL);
  return result;
}

int64_t fsh_rt_pty_resize(int64_t handle, int64_t cols, int64_t rows) {
  if (!handle || cols <= 0 || rows <= 0 || cols > 65535 || rows > 65535) return EINVAL;
  fsh_pty *pty = (fsh_pty *)(intptr_t)handle;

  pthread_mutex_lock(&pty->lock);
  int fd = pty->master_fd;
  int64_t err = 0;
  if (fd < 0) {
    err = EBADF;
  } else {
    struct winsize ws;
    memset(&ws, 0, sizeof ws);
    ws.ws_col = (unsigned short)cols;
    ws.ws_row = (unsigned short)rows;
    if (ioctl(fd, TIOCSWINSZ, &ws) != 0) err = errno;
  }
  pthread_mutex_unlock(&pty->lock);
  return err;
}

int64_t fsh_rt_pty_kill(int64_t handle, int64_t sig) {
  if (!handle) return EINVAL;
  fsh_pty *pty = (fsh_pty *)(intptr_t)handle;

  pthread_mutex_lock(&pty->lock);
  pid_t pid = pty->pid;
  int32_t exited = pty->exited;
  pthread_mutex_unlock(&pty->lock);

  if (exited) return 0;
  if (pid <= 1 || (int64_t)pid > INT_MAX) return EINVAL;
  if (kill(-pid, (int)sig) == 0) return 0;
  if (errno == ESRCH) return 0;
  return errno;
}

int32_t fsh_rt_pty_try_wait(int64_t handle, int64_t *out_code, int64_t *out_signal) {
  if (!handle) {
    if (out_code) *out_code = -1;
    if (out_signal) *out_signal = 0;
    return 1;
  }
  fsh_pty *pty = (fsh_pty *)(intptr_t)handle;

  pthread_mutex_lock(&pty->lock);
  if (pty->exited) {
    if (out_code) *out_code = pty->exit_code;
    if (out_signal) *out_signal = pty->exit_signal;
    pthread_mutex_unlock(&pty->lock);
    return 1;
  }
  if (pty->pid <= 0) {
    pty->exited = 1;
    if (out_code) *out_code = -1;
    if (out_signal) *out_signal = 0;
    pthread_mutex_unlock(&pty->lock);
    return 1;
  }
  int status = 0;
  pid_t w = waitpid(pty->pid, &status, WNOHANG);
  if (w == pty->pid) {
    pty->exited = 1;
    pty->exit_code = WIFEXITED(status) ? (int64_t)WEXITSTATUS(status) : -1;
    pty->exit_signal = WIFSIGNALED(status) ? (int64_t)WTERMSIG(status) : 0;
    if (out_code) *out_code = pty->exit_code;
    if (out_signal) *out_signal = pty->exit_signal;
    pthread_mutex_unlock(&pty->lock);
    return 1;
  }
  if (w < 0 && errno == ECHILD) {
    pty->exited = 1;
    pty->exit_code = -1;
    pty->exit_signal = 0;
    if (out_code) *out_code = -1;
    if (out_signal) *out_signal = 0;
    pthread_mutex_unlock(&pty->lock);
    return 1;
  }
  pthread_mutex_unlock(&pty->lock);
  return 0;
}

void fsh_rt_pty_close(int64_t handle) {
  if (!handle) return;
  fsh_pty *pty = (fsh_pty *)(intptr_t)handle;

  pthread_mutex_lock(&pty->lock);
  int fd = pty->master_fd;
  pty->master_fd = -1;
  pthread_mutex_unlock(&pty->lock);

  if (fd >= 0) {
    if (fsh_poller >= 0) fsh_io_forget(fd);
    close(fd);
  }
  if (pty->read_wake) fsh_rt_channel_close(pty->read_wake);
  if (pty->write_wake) fsh_rt_channel_close(pty->write_wake);
}

void fsh_rt_pty_release(int64_t handle) {
  if (!handle) return;
  fsh_rt_pty_close(handle);
  fsh_pty_release((fsh_pty *)(intptr_t)handle);
}

#endif
