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
#ifdef F_SETNOSIGPIPE
  // macOS sends a pipe's SIGPIPE to the process, where another thread may take it.
  if (in[1] >= 0) fcntl(in[1], F_SETNOSIGPIPE, 1);
#endif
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

// Background reaper for children whose handles were dropped while still running: one detached
// thread polls waitpid(..., WNOHANG) on each dropped pid until it exits, so dropped children never
// remain as zombies and waited-for children are never stolen by waitpid(-1).
static pthread_mutex_t fsh_reap_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_reap_cond = PTHREAD_COND_INITIALIZER;
static pid_t *fsh_reap_pids = NULL;
static int64_t fsh_reap_count = 0, fsh_reap_cap = 0;
static int32_t fsh_reap_running = 0;

static void *fsh_reap_work(void *arg) {
  (void)arg;
  pthread_mutex_lock(&fsh_reap_lock);
  for (;;) {
    int64_t i = 0;
    while (i < fsh_reap_count) {
      pid_t w = waitpid(fsh_reap_pids[i], NULL, WNOHANG);
      if (w == fsh_reap_pids[i] || (w < 0 && errno != EINTR)) {
        fsh_reap_pids[i] = fsh_reap_pids[--fsh_reap_count];
      } else {
        i++;
      }
    }
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    if (fsh_reap_count > 0) {
      until.tv_nsec += 20000000;
      if (until.tv_nsec >= 1000000000) {
        until.tv_sec += 1;
        until.tv_nsec -= 1000000000;
      }
      pthread_cond_timedwait(&fsh_reap_cond, &fsh_reap_lock, &until);
    } else {
      until.tv_sec += 1;
      int waited = pthread_cond_timedwait(&fsh_reap_cond, &fsh_reap_lock, &until);
      if (waited == ETIMEDOUT && fsh_reap_count == 0) {
        fsh_reap_running = 0;
        pthread_mutex_unlock(&fsh_reap_lock);
        fsh_thread_leave();
        return NULL;
      }
    }
  }
}

static void fsh_reap_add(pid_t pid) {
  pthread_mutex_lock(&fsh_reap_lock);
  if (fsh_reap_count == fsh_reap_cap) {
    int64_t cap = fsh_reap_cap ? fsh_reap_cap * 2 : 16;
    fsh_reap_pids = fsh_xrealloc(fsh_reap_pids, (size_t)cap * sizeof(pid_t));
    fsh_reap_cap = cap;
  }
  fsh_reap_pids[fsh_reap_count++] = pid;
  if (!fsh_reap_running) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    pthread_t thread;
    if (pthread_create(&thread, &attr, fsh_reap_work, NULL) == 0) fsh_reap_running = 1;
    pthread_attr_destroy(&attr);
  }
  pthread_cond_signal(&fsh_reap_cond);
  pthread_mutex_unlock(&fsh_reap_lock);
}

// A handle fsh_rt_spawn_finish never took, as when nothing waited for the child: its pipes are
// closed and it is reaped now if it has already ended, or queued for the background reaper.
void fsh_rt_spawn_release(int64_t handle) {
  fsh_child *child = (fsh_child *)(intptr_t)handle;
  int fds[3] = { child->in, child->out, child->err };
  for (int i = 0; i < 3; i++) if (fds[i] >= 0) close(fds[i]);
  pid_t pid = child->pid;
  fsh_rt_free(child->input);
  fsh_rt_free(child);
  if (pid > 0 && waitpid(pid, NULL, WNOHANG) == 0) fsh_reap_add(pid);
}

// Sends a signal to an entire process group. Rejects pgid <= 1 or pgid > INT_MAX so -(pid_t)pgid
// can never be 0, -1, overflow signed pid_t, or truncate to 0. Gives 0, or the errno that refused
// it (EINVAL for an invalid pgid, ESRCH when no process remains in the group).
int64_t fsh_rt_child_kill_group(int64_t pgid, int64_t sig) {
  if (pgid <= 1 || pgid > INT_MAX) return EINVAL;
  return kill(-(pid_t)pgid, (int)sig) == 0 ? 0 : errno;
}

// The write end of a started child's stdin pipe, taken from its handle so fsh_rt_spawn_finish
// neither writes to nor closes it: the caller writes while the child runs, and closes it. -1 when
// stdin wasn't piped.
int64_t fsh_rt_spawn_stdin(int64_t handle) {
  fsh_child *child = (fsh_child *)(intptr_t)handle;
  int fd = child->in;
  child->in = -1;
  return fd;
}

// Writes all of data to a child's stdin, giving 0 or the errno that stopped it: EPIPE once the
// child has closed its end, which mustn't end this process with SIGPIPE, so the signal is held
// back on this thread and a pending one taken. Blocks, so std runs it on the blocking pool.
int64_t fsh_rt_spawn_write(int64_t fd, const uint8_t *data, int64_t length) {
  sigset_t pipe_only, before, pending;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &pipe_only, &before);
#ifdef F_SETNOSIGPIPE
  // macOS sends a pipe's SIGPIPE to the process, where another thread may take it.
  fcntl((int)fd, F_SETNOSIGPIPE, 1);
#endif
  int64_t failure = 0, written = 0;
  while (written < length) {
    ssize_t n = write((int)fd, data + written, (size_t)(length - written));
    if (n >= 0) written += n;
    else if (errno != EINTR) {
      failure = errno;
      break;
    }
  }
  sigpending(&pending);
  if (sigismember(&pending, SIGPIPE)) {
    int taken;
    sigwait(&pipe_only, &taken);
  }
  pthread_sigmask(SIG_SETMASK, &before, NULL);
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
  char **envp = NULL;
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
  if (!failure && (flags & 60)) fflush(stdout);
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
    // macOS 26 deprecates the _np name for posix_spawn_file_actions_addchdir, which older
    // systems lack.
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
    if (dir) posix_spawn_file_actions_addchdir_np(&actions, dir);
#pragma GCC diagnostic pop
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
    // This process's environment, and the PATH the command is looked for on, can't change while
    // the child is given them.
    fsh_env_hold();
#ifdef FSH_SPAWN_FORKS_FOR_DIR
    failure = dir ? fsh_spawn_in(&pid, path, dir, pipes, flags, argv, envp ? envp : environ) : posix_spawnp(&pid, path, &actions, &attributes, argv, envp ? envp : environ);
#else
    failure = posix_spawnp(&pid, path, &actions, &attributes, argv, envp ? envp : environ);
#endif
    fsh_env_release();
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
    } else failure = fsh_child_wait(pid, in[1], outp[0], errp[0], (const uint8_t *)input->data, input->length, numbers, out, err, 0, flags >> 12);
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
  if (envp) {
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
  FSH_TL_ROLE("blocking");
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
    FSH_ASSUME(task->refs > 1); // the task polling holds a reference besides the job's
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

// In-memory virtual network (TCP, UDP, Unix sockets) and fault injection for deterministic
// simulation mode. Active only when FISH_SIM_SEED is set; zero impact on real sockets.
enum {
  FSH_SIM_EV_ACCEPT = 1,
  FSH_SIM_EV_CONN_FAIL = 2,
  FSH_SIM_EV_DATA = 3,
  FSH_SIM_EV_EOF = 4,
  FSH_SIM_EV_RESET = 5,
  FSH_SIM_EV_UDP_DGRAM = 6,
};

#define FSH_SIM_UDP_QUEUE_MAX 1024

typedef struct {
  uint8_t *data;
  int64_t len;
  char from_host[64];
  uint16_t from_port;
} fsh_sim_dgram;

typedef struct fsh_sim_sock {
  int64_t refs;
  int32_t kind; // 0 listener (TCP or Unix), 1 stream (TCP or Unix), 2 UDP
  int32_t is_unix;
  int64_t unix_ino;
  char unix_path[128];
  int32_t closed;
  int32_t peer_eof;
  int32_t peer_reset;
  // Whether the stream's write half was shut down, after which writing fails as on a real socket.
  int32_t wr_shut;
  int32_t connect_state; // 0 connected, 1 connecting, 2 failed
  int connect_errno;
  int32_t udp_connected;
  int32_t udp_broadcast;
  int32_t udp_mcast_ttl;
  int32_t udp_mcast_loop;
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
  // UDP datagram receive queue.
  fsh_sim_dgram *udp_q;
  int64_t udp_head, udp_count, udp_cap;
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
  char from_host[64];
  uint16_t from_port;
} fsh_sim_event;

typedef struct {
  char a[96];
  char b[96];
  int directional;
} fsh_sim_partition_rule;

typedef struct {
  char host[96];
  char ip[64];
} fsh_sim_dns_entry;

typedef struct {
  char src[96];
  char dst[96];
  int directional;
  int has_delay;
  int64_t delay_min_ms;
  int64_t delay_max_ms;
  int has_drop;
  double drop_rate;
  int has_reorder;
  double reorder_rate;
} fsh_sim_link_rule;

static fsh_sim_sock **fsh_sim_listeners = NULL;
static int64_t fsh_sim_listener_count = 0, fsh_sim_listener_cap = 0;
static fsh_sim_sock **fsh_sim_udp_sockets = NULL;
static int64_t fsh_sim_udp_count = 0, fsh_sim_udp_cap = 0;
static fsh_sim_event *fsh_sim_events = NULL;
static int64_t fsh_sim_event_count = 0, fsh_sim_event_cap = 0;
static fsh_sim_partition_rule *fsh_sim_partitions = NULL;
static int64_t fsh_sim_partition_count = 0, fsh_sim_partition_cap = 0;
static fsh_sim_dns_entry *fsh_sim_dns = NULL;
static int64_t fsh_sim_dns_count = 0, fsh_sim_dns_cap = 0;
static fsh_sim_link_rule *fsh_sim_links = NULL;
static int64_t fsh_sim_link_count = 0, fsh_sim_link_cap = 0;
static int64_t fsh_sim_delay_min_ms = 0, fsh_sim_delay_max_ms = 0;
static double fsh_sim_drop_rate = 0.0;
static uint16_t fsh_sim_next_port = 10000;
static uint16_t fsh_sim_udp_next_port = 10000;
static int32_t fsh_sim_stopping = 0;

static void fsh_sim_sock_retain(fsh_sim_sock *s) {
  if (s) s->refs++;
}

static void fsh_sim_udp_drain(fsh_sim_sock *s) {
  while (s->udp_count > 0) {
    free(s->udp_q[s->udp_head].data);
    s->udp_head = (s->udp_head + 1) % s->udp_cap;
    s->udp_count--;
  }
}

static void fsh_sim_sock_release(fsh_sim_sock *s) {
  if (!s || --s->refs > 0) return;
  fsh_waiters_free(&s->waiters);
  fsh_sim_udp_drain(s);
  free(s->udp_q);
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
    fsh_sim_events = fsh_xrealloc(fsh_sim_events, (size_t)cap * sizeof(fsh_sim_event));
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

static int64_t fsh_sim_sample_delay_range_ns(int64_t min_ms, int64_t max_ms) {
  if (max_ms <= 0) return 0;
  if (min_ms < 0) min_ms = 0;
  if (max_ms < min_ms) max_ms = min_ms;
  uint64_t span = (uint64_t)(max_ms - min_ms);
  int64_t ms = min_ms;
  if (span > 0) {
    uint64_t range = span + 1ULL;
    uint64_t off = range == 0 ? fsh_sim_next_u64(fsh_sim_sched_rng) : (fsh_sim_next_u64(fsh_sim_sched_rng) % range);
    if (off > (uint64_t)(INT64_MAX - ms)) ms = INT64_MAX;
    else ms += (int64_t)off;
  }
  if (ms > (INT64_MAX - fsh_sim_now_ns) / 1000000) return INT64_MAX - fsh_sim_now_ns;
  return ms * 1000000LL;
}

static int64_t fsh_sim_sample_delay_ns(void) {
  return fsh_sim_sample_delay_range_ns(fsh_sim_delay_min_ms, fsh_sim_delay_max_ms);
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

static int fsh_sim_link_match(const fsh_sim_link_rule *r, const char *sh, uint16_t sp, const char *dh, uint16_t dp) {
  if (fsh_sim_endpoint_match(r->src, sh, sp) && fsh_sim_endpoint_match(r->dst, dh, dp)) return 1;
  if (!r->directional && fsh_sim_endpoint_match(r->src, dh, dp) && fsh_sim_endpoint_match(r->dst, sh, sp)) return 1;
  return 0;
}

static int64_t fsh_sim_sample_delay_ns_for(const char *sh, uint16_t sp, const char *dh, uint16_t dp) {
  for (int64_t i = fsh_sim_link_count - 1; i >= 0; i--) {
    if (fsh_sim_links[i].has_delay && fsh_sim_link_match(&fsh_sim_links[i], sh, sp, dh, dp)) {
      return fsh_sim_sample_delay_range_ns(fsh_sim_links[i].delay_min_ms, fsh_sim_links[i].delay_max_ms);
    }
  }
  return fsh_sim_sample_delay_ns();
}

static int64_t fsh_sim_next_deliver_at(fsh_sim_sock *sender) {
  int64_t d = fsh_sim_sample_delay_ns();
  int64_t at = fsh_sim_now_ns + d;
  if (sender && at < sender->last_deliver_at) at = sender->last_deliver_at;
  if (sender) sender->last_deliver_at = at;
  return at;
}

static int64_t fsh_sim_next_deliver_at_for(fsh_sim_sock *sender, const char *sh, uint16_t sp, const char *dh, uint16_t dp) {
  int64_t d = fsh_sim_sample_delay_ns_for(sh, sp, dh, dp);
  int64_t at = d > INT64_MAX - fsh_sim_now_ns ? INT64_MAX : fsh_sim_now_ns + d;
  if (sender && at < sender->last_deliver_at) at = sender->last_deliver_at;
  if (sender) sender->last_deliver_at = at;
  return at;
}

static int fsh_sim_should_drop_rate(double rate) {
  if (rate <= 0.0) return 0;
  if (rate >= 1.0) return 1;
  return fsh_sim_next_f64(fsh_sim_sched_rng) < rate;
}

static int fsh_sim_should_drop(void) {
  return fsh_sim_should_drop_rate(fsh_sim_drop_rate);
}

static int fsh_sim_should_drop_for(const char *sh, uint16_t sp, const char *dh, uint16_t dp) {
  for (int64_t i = fsh_sim_link_count - 1; i >= 0; i--) {
    if (fsh_sim_links[i].has_drop && fsh_sim_link_match(&fsh_sim_links[i], sh, sp, dh, dp)) {
      return fsh_sim_should_drop_rate(fsh_sim_links[i].drop_rate);
    }
  }
  return fsh_sim_should_drop();
}

static int64_t fsh_sim_reorder_extra_ns_for(const char *sh, uint16_t sp, const char *dh, uint16_t dp) {
  for (int64_t i = fsh_sim_link_count - 1; i >= 0; i--) {
    if (fsh_sim_links[i].has_reorder && fsh_sim_link_match(&fsh_sim_links[i], sh, sp, dh, dp)) {
      double rate = fsh_sim_links[i].reorder_rate;
      if (rate <= 0.0) return 0;
      if (rate >= 1.0 || fsh_sim_next_f64(fsh_sim_sched_rng) < rate) {
        return fsh_sim_sample_delay_range_ns(1, 40);
      }
      return 0;
    }
  }
  return 0;
}

// Returns 1 if blocked by a symmetric partition, 2 if blocked only by a directional partition
// (h1 -> h2), and 0 if not partitioned.
static int fsh_sim_is_partitioned(const char *h1, uint16_t p1, const char *h2, uint16_t p2) {
  int dir_hit = 0;
  for (int64_t i = 0; i < fsh_sim_partition_count; i++) {
    const char *a = fsh_sim_partitions[i].a;
    const char *b = fsh_sim_partitions[i].b;
    if (fsh_sim_partitions[i].directional) {
      if (fsh_sim_endpoint_match(a, h1, p1) && fsh_sim_endpoint_match(b, h2, p2)) {
        dir_hit = 2;
      }
    } else {
      if ((fsh_sim_endpoint_match(a, h1, p1) && fsh_sim_endpoint_match(b, h2, p2)) ||
          (fsh_sim_endpoint_match(a, h2, p2) && fsh_sim_endpoint_match(b, h1, p1))) {
        return 1;
      }
    }
  }
  return dir_hit;
}

static void fsh_sim_dns_set(const char *host, const char *ip) {
  if (!host || !host[0]) return;
  if (!ip || !ip[0]) {
    for (int64_t i = 0; i < fsh_sim_dns_count;) {
      if (strcmp(fsh_sim_dns[i].host, host) == 0) {
        fsh_sim_dns[i] = fsh_sim_dns[--fsh_sim_dns_count];
      } else {
        i++;
      }
    }
    return;
  }
  for (int64_t i = 0; i < fsh_sim_dns_count; i++) {
    if (strcmp(fsh_sim_dns[i].host, host) == 0) {
      snprintf(fsh_sim_dns[i].ip, sizeof fsh_sim_dns[i].ip, "%s", ip);
      return;
    }
  }
  if (fsh_sim_dns_count == fsh_sim_dns_cap) {
    int64_t cap = fsh_sim_dns_cap ? fsh_sim_dns_cap * 2 : 8;
    fsh_sim_dns = fsh_xrealloc(fsh_sim_dns, (size_t)cap * sizeof(fsh_sim_dns_entry));
    fsh_sim_dns_cap = cap;
  }
  snprintf(fsh_sim_dns[fsh_sim_dns_count].host, sizeof fsh_sim_dns[0].host, "%s", host);
  snprintf(fsh_sim_dns[fsh_sim_dns_count].ip, sizeof fsh_sim_dns[0].ip, "%s", ip);
  fsh_sim_dns_count++;
}

static void fsh_sim_dns_remove(const char *host) {
  if (!host || !host[0]) {
    fsh_sim_dns_count = 0;
    return;
  }
  fsh_sim_dns_set(host, "");
}

static int fsh_sim_dns_resolve(const char *host, int64_t family, char out[64]) {
  if (!host || !host[0]) return 0;
  for (int64_t i = 0; i < fsh_sim_dns_count; i++) {
    if (strcmp(fsh_sim_dns[i].host, host) == 0) {
      int is_v6 = strchr(fsh_sim_dns[i].ip, ':') != NULL;
      if (family == 4 && is_v6) continue;
      if (family == 6 && !is_v6) continue;
      snprintf(out, 64, "%s", fsh_sim_dns[i].ip);
      return 1;
    }
  }
  return 0;
}

static fsh_sim_link_rule *fsh_sim_link_upsert(const char *src, const char *dst, int directional) {
  for (int64_t i = 0; i < fsh_sim_link_count; i++) {
    if (fsh_sim_links[i].directional == directional &&
        ((strcmp(fsh_sim_links[i].src, src) == 0 && strcmp(fsh_sim_links[i].dst, dst) == 0) ||
         (!directional && strcmp(fsh_sim_links[i].src, dst) == 0 && strcmp(fsh_sim_links[i].dst, src) == 0))) {
      return &fsh_sim_links[i];
    }
  }
  if (fsh_sim_link_count == fsh_sim_link_cap) {
    int64_t cap = fsh_sim_link_cap ? fsh_sim_link_cap * 2 : 8;
    fsh_sim_links = fsh_xrealloc(fsh_sim_links, (size_t)cap * sizeof(fsh_sim_link_rule));
    fsh_sim_link_cap = cap;
  }
  fsh_sim_link_rule *r = &fsh_sim_links[fsh_sim_link_count++];
  memset(r, 0, sizeof *r);
  snprintf(r->src, sizeof r->src, "%s", src);
  snprintf(r->dst, sizeof r->dst, "%s", dst);
  r->directional = directional;
  return r;
}

static int fsh_sim_parse_pipe_prefix(const char *spec, char src[96], char dst[96], int *dir, const char **rest) {
  const char *p1 = strchr(spec, '|');
  if (!p1) return 0;
  const char *p2 = strchr(p1 + 1, '|');
  if (!p2) return 0;
  size_t n1 = (size_t)(p1 - spec);
  if (n1 >= 96) n1 = 95;
  memcpy(src, spec, n1);
  src[n1] = '\0';
  size_t n2 = (size_t)(p2 - (p1 + 1));
  if (n2 >= 96) n2 = 95;
  memcpy(dst, p1 + 1, n2);
  dst[n2] = '\0';
  const char *p3 = strchr(p2 + 1, '|');
  *dir = (p2[1] == '1') ? 1 : 0;
  *rest = p3 ? (p3 + 1) : "";
  return 1;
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
    if (!l->closed && !l->is_unix && l->port == port && (fsh_sim_host_matches(l->host, host) || fsh_sim_host_matches(host, l->host))) return 1;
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

static int fsh_sim_udp_port_in_use(const char *host, uint16_t port) {
  for (int64_t i = 0; i < fsh_sim_udp_count; i++) {
    fsh_sim_sock *u = fsh_sim_udp_sockets[i];
    if (!u->closed && u->port == port && (fsh_sim_host_matches(u->host, host) || fsh_sim_host_matches(host, u->host))) return 1;
  }
  return 0;
}

static uint16_t fsh_sim_udp_alloc_port(const char *host) {
  for (int tries = 0; tries < 50000; tries++) {
    uint16_t p = fsh_sim_udp_next_port++;
    if (fsh_sim_udp_next_port > 60000) fsh_sim_udp_next_port = 10000;
    if (!fsh_sim_udp_port_in_use(host, p)) return p;
  }
  return 0;
}

static void fsh_sim_udp_add(fsh_sim_sock *u) {
  if (fsh_sim_udp_count == fsh_sim_udp_cap) {
    int64_t cap = fsh_sim_udp_cap ? fsh_sim_udp_cap * 2 : 16;
    fsh_sim_udp_sockets = fsh_xrealloc(fsh_sim_udp_sockets, (size_t)cap * sizeof(fsh_sim_sock *));
    fsh_sim_udp_cap = cap;
  }
  fsh_sim_udp_sockets[fsh_sim_udp_count++] = u;
}

static void fsh_sim_udp_remove(fsh_sim_sock *u) {
  for (int64_t i = 0; i < fsh_sim_udp_count; i++) {
    if (fsh_sim_udp_sockets[i] == u) {
      fsh_sim_udp_sockets[i] = fsh_sim_udp_sockets[--fsh_sim_udp_count];
      return;
    }
  }
}

static fsh_sim_sock *fsh_sim_udp_find(const char *host, uint16_t port) {
  fsh_sim_sock *wild = NULL;
  for (int64_t i = 0; i < fsh_sim_udp_count; i++) {
    fsh_sim_sock *u = fsh_sim_udp_sockets[i];
    if (u->closed || u->port != port) continue;
    if (strcmp(u->host, host) == 0) return u;
    if (!wild && fsh_sim_host_matches(u->host, host)) wild = u;
  }
  return wild;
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
    fsh_sim_listeners = fsh_xrealloc(fsh_sim_listeners, (size_t)cap * sizeof(fsh_sim_sock *));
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
    if (!l->closed && !l->is_unix && l->port == port && fsh_sim_host_matches(l->host, host)) return l;
  }
  return NULL;
}

static fsh_sim_sock *fsh_sim_unix_listener_find(int64_t ino) {
  for (int64_t i = 0; i < fsh_sim_listener_count; i++) {
    fsh_sim_sock *l = fsh_sim_listeners[i];
    if (!l->closed && l->is_unix && l->unix_ino == ino) return l;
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
  } else if (s->kind == 2) {
    fsh_sim_udp_remove(s);
    fsh_sim_udp_drain(s);
    fsh_sim_wake_all(&s->waiters);
  } else {
    fsh_sim_wake_all(&s->waiters);
    fsh_sim_sock *peer = s->peer;
    s->peer = NULL;
    if (peer) {
      if (!peer->closed && !fsh_sim_stopping) {
        int64_t at = fsh_sim_next_deliver_at(s);
        fsh_sim_sock_retain(peer);
        fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_EOF, 0, peer, NULL, NULL, 0, "", 0 });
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
    int part = 0;
    if (cli) {
      if (l->is_unix) part = fsh_sim_is_partitioned(cli->unix_path, 0, l->unix_path, 0);
      else part = fsh_sim_is_partitioned(cli->host, cli->port, l->host, l->port) || fsh_sim_is_partitioned(cli->host, cli->port, srv->host, srv->port);
    }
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
        fsh_socket **q = fsh_xmalloc((size_t)cap * sizeof(fsh_socket *));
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
      const char *dh = dst->is_unix ? dst->unix_path : dst->host;
      const char *ph = dst->is_unix ? dst->unix_path : dst->peer_host;
      int part = fsh_sim_is_partitioned(ph, dst->peer_port, dh, dst->port);
      if (part == 1) {
        dst->peer_reset = 1;
        fsh_sim_wake_all(&dst->waiters);
      } else if (part == 0 && dst->rx_len <= INT64_MAX - ev.len) {
        if (dst->rx_head > INT64_MAX - dst->rx_len || dst->rx_head + dst->rx_len > dst->rx_cap - ev.len) {
          if (dst->rx_head > 0 && dst->rx_len > 0) memmove(dst->rx, dst->rx + dst->rx_head, (size_t)dst->rx_len);
          dst->rx_head = 0;
          if (dst->rx_len + ev.len > dst->rx_cap) {
            int64_t need = dst->rx_len + ev.len;
            int64_t cap = dst->rx_cap ? dst->rx_cap : 4096;
            while (cap < need) {
              if (cap > INT64_MAX / 2) { cap = need; break; }
              cap *= 2;
            }
            dst->rx = fsh_xrealloc(dst->rx, (size_t)cap);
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
  } else if (ev.kind == FSH_SIM_EV_UDP_DGRAM) {
    fsh_sim_sock *dst = ev.dst;
    int keep = 0;
    if (!dst->closed && dst->kind == 2 && dst->udp_count < FSH_SIM_UDP_QUEUE_MAX) {
      int part = fsh_sim_is_partitioned(ev.from_host, ev.from_port, dst->host, dst->port);
      int peer_ok = !dst->udp_connected ||
        (dst->peer_port == ev.from_port && (strcmp(dst->peer_host, ev.from_host) == 0 || fsh_sim_host_matches(dst->peer_host, ev.from_host)));
      if (!part && peer_ok) {
        if (dst->udp_count == dst->udp_cap) {
          int64_t cap = dst->udp_cap ? dst->udp_cap * 2 : 16;
          fsh_sim_dgram *q = fsh_xmalloc((size_t)cap * sizeof(fsh_sim_dgram));
          for (int64_t i = 0; i < dst->udp_count; i++) q[i] = dst->udp_q[(dst->udp_head + i) % dst->udp_cap];
          free(dst->udp_q);
          dst->udp_q = q;
          dst->udp_head = 0;
          dst->udp_cap = cap;
        }
        int64_t slot = (dst->udp_head + dst->udp_count) % dst->udp_cap;
        dst->udp_q[slot].data = ev.data;
        dst->udp_q[slot].len = ev.len;
        snprintf(dst->udp_q[slot].from_host, sizeof dst->udp_q[slot].from_host, "%s", ev.from_host);
        dst->udp_q[slot].from_port = ev.from_port;
        dst->udp_count++;
        keep = 1;
        fsh_sim_wake_all(&dst->waiters);
      }
    }
    if (!keep) free(ev.data);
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
  free(fsh_sim_udp_sockets);
  fsh_sim_udp_sockets = NULL;
  fsh_sim_udp_count = fsh_sim_udp_cap = 0;
  free(fsh_sim_partitions);
  fsh_sim_partitions = NULL;
  fsh_sim_partition_count = fsh_sim_partition_cap = 0;
  free(fsh_sim_dns);
  fsh_sim_dns = NULL;
  fsh_sim_dns_count = fsh_sim_dns_cap = 0;
  free(fsh_sim_links);
  fsh_sim_links = NULL;
  fsh_sim_link_count = fsh_sim_link_cap = 0;
  fsh_sim_root_ip[0] = '\0';
  fsh_sim_fs_free();
}

static int fsh_sim_normalize_host(fsh_str *host, int64_t port, char out[64], int allow_localhost, fsh_str **message) {
  char *text = fsh_rt_str_cstring(host);
  if (text && fsh_sim_dns_resolve(text, 0, out)) {
    fsh_rt_free(text);
    if (port < 0 || port > 65535) {
      struct sockaddr_storage dummy;
      fsh_address(host, port, &dummy, message);
      return 0;
    }
    return 1;
  }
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
  if (strcmp(a, "@node.ip") == 0) {
    char *dst_ip = fsh_current ? fsh_current->sim_node_ip : fsh_sim_root_ip;
    snprintf(dst_ip, 64, "%s", b);
    return;
  }
  if (strncmp(a, "@dns:", 5) == 0) {
    fsh_sim_dns_set(a + 5, b);
    return;
  }
  if (strcmp(a, "@link.delay") == 0) {
    char src[96], dst[96];
    int dir = 0;
    const char *rest = "";
    if (fsh_sim_parse_pipe_prefix(b, src, dst, &dir, &rest)) {
      const char *sep = strchr(rest, '|');
      int64_t min_ms = strtoll(rest, NULL, 10);
      int64_t max_ms = sep ? strtoll(sep + 1, NULL, 10) : min_ms;
      if (min_ms < 0) min_ms = 0;
      if (max_ms < min_ms) max_ms = min_ms;
      fsh_sim_link_rule *r = fsh_sim_link_upsert(src, dst, dir);
      r->has_delay = 1;
      r->delay_min_ms = min_ms;
      r->delay_max_ms = max_ms;
    }
    return;
  }
  if (strcmp(a, "@link.drop") == 0) {
    char src[96], dst[96];
    int dir = 0;
    const char *rest = "";
    if (fsh_sim_parse_pipe_prefix(b, src, dst, &dir, &rest)) {
      double rate = strtod(rest, NULL);
      if (isnan(rate) || rate < 0.0) rate = 0.0;
      if (rate > 1.0) rate = 1.0;
      fsh_sim_link_rule *r = fsh_sim_link_upsert(src, dst, dir);
      r->has_drop = 1;
      r->drop_rate = rate;
    }
    return;
  }
  if (strcmp(a, "@link.reorder") == 0) {
    char src[96], dst[96];
    int dir = 0;
    const char *rest = "";
    if (fsh_sim_parse_pipe_prefix(b, src, dst, &dir, &rest)) {
      double rate = strtod(rest, NULL);
      if (isnan(rate) || rate < 0.0) rate = 0.0;
      if (rate > 1.0) rate = 1.0;
      fsh_sim_link_rule *r = fsh_sim_link_upsert(src, dst, dir);
      r->has_reorder = 1;
      r->reorder_rate = rate;
    }
    return;
  }
  int directional = 0;
  const char *ea = a;
  if (strncmp(a, "@dir:", 5) == 0) {
    directional = 1;
    ea = a + 5;
  }
  char ka[96], kb[96];
  snprintf(ka, sizeof ka, "%s", ea);
  snprintf(kb, sizeof kb, "%s", b);
  for (int64_t i = 0; i < fsh_sim_partition_count; i++) {
    if (fsh_sim_partitions[i].directional == directional &&
        ((strcmp(fsh_sim_partitions[i].a, ka) == 0 && strcmp(fsh_sim_partitions[i].b, kb) == 0) ||
         (!directional && strcmp(fsh_sim_partitions[i].a, kb) == 0 && strcmp(fsh_sim_partitions[i].b, ka) == 0))) {
      return;
    }
  }
  if (fsh_sim_partition_count == fsh_sim_partition_cap) {
    int64_t cap = fsh_sim_partition_cap ? fsh_sim_partition_cap * 2 : 8;
    fsh_sim_partitions = fsh_xrealloc(fsh_sim_partitions, (size_t)cap * sizeof(fsh_sim_partition_rule));
    fsh_sim_partition_cap = cap;
  }
  snprintf(fsh_sim_partitions[fsh_sim_partition_count].a, sizeof fsh_sim_partitions[0].a, "%s", ka);
  snprintf(fsh_sim_partitions[fsh_sim_partition_count].b, sizeof fsh_sim_partitions[0].b, "%s", kb);
  fsh_sim_partitions[fsh_sim_partition_count].directional = directional;
  fsh_sim_partition_count++;
}

void fsh_rt_sim_heal(const char *a, const char *b) {
  fsh_sim_init();
  if (!FSH_VIRTUAL || !a || !b) return;
  if (strcmp(a, "@dns") == 0) {
    fsh_sim_dns_remove("");
    return;
  }
  if (strncmp(a, "@dns:", 5) == 0) {
    fsh_sim_dns_remove(a + 5);
    return;
  }
  if (strcmp(a, "@link") == 0) {
    if (!b[0]) {
      fsh_sim_link_count = 0;
      return;
    }
    char src[96], dst[96];
    int dir = 0;
    const char *rest = "";
    if (fsh_sim_parse_pipe_prefix(b, src, dst, &dir, &rest)) {
      for (int64_t i = 0; i < fsh_sim_link_count;) {
        if (fsh_sim_links[i].directional == dir &&
            ((strcmp(fsh_sim_links[i].src, src) == 0 && strcmp(fsh_sim_links[i].dst, dst) == 0) ||
             (!dir && strcmp(fsh_sim_links[i].src, dst) == 0 && strcmp(fsh_sim_links[i].dst, src) == 0))) {
          fsh_sim_links[i] = fsh_sim_links[--fsh_sim_link_count];
        } else {
          i++;
        }
      }
    }
    return;
  }
  int directional = 0;
  const char *ea = a;
  if (strncmp(a, "@dir:", 5) == 0) {
    directional = 1;
    ea = a + 5;
  }
  char ka[96], kb[96];
  snprintf(ka, sizeof ka, "%s", ea);
  snprintf(kb, sizeof kb, "%s", b);
  for (int64_t i = 0; i < fsh_sim_partition_count;) {
    if (fsh_sim_partitions[i].directional == directional &&
        ((strcmp(fsh_sim_partitions[i].a, ka) == 0 && strcmp(fsh_sim_partitions[i].b, kb) == 0) ||
         (!directional && strcmp(fsh_sim_partitions[i].a, kb) == 0 && strcmp(fsh_sim_partitions[i].b, ka) == 0))) {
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
  fsh_sim_link_count = 0;
  fsh_sim_delay_min_ms = 0;
  fsh_sim_delay_max_ms = 0;
  fsh_sim_drop_rate = 0.0;
  fsh_rt_sim_fs_reset_faults();
}

// A restart: serve's TCP listener handed to a new copy of the program, named to it in
// FISH_LISTEN_FDS, with FISH_READY_FD the pipe it says on that it listens. The old process stops
// accepting only once it has, so no connection is refused in between.

