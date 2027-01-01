#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32) && !defined(__wasi__)
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>

typedef struct {
  const char *name;
  void **slot;
} fsh_hotpatch_entry;

static pthread_mutex_t fsh_hotpatch_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_hotpatch_entry *fsh_hotpatch_entries = NULL;
static size_t fsh_hotpatch_count = 0;
static size_t fsh_hotpatch_cap = 0;

static pthread_once_t fsh_hotpatch_init_once = PTHREAD_ONCE_INIT;
static int fsh_hotpatch_pipe[2] = { -1, -1 };
static char *fsh_hotpatch_control = NULL;

void fsh_rt_hotpatch_register(const char *name, void **slot) {
  if (!name || !slot) return;
  pthread_mutex_lock(&fsh_hotpatch_lock);
  for (size_t i = 0; i < fsh_hotpatch_count; i++) {
    if (fsh_hotpatch_entries[i].slot == slot) {
      fsh_hotpatch_entries[i].name = name;
      pthread_mutex_unlock(&fsh_hotpatch_lock);
      return;
    }
  }
  if (fsh_hotpatch_count == fsh_hotpatch_cap) {
    size_t next_cap = fsh_hotpatch_cap ? fsh_hotpatch_cap * 2 : 32;
    fsh_hotpatch_entry *grown = (fsh_hotpatch_entry *)realloc(
      fsh_hotpatch_entries, next_cap * sizeof(fsh_hotpatch_entry));
    if (!grown) {
      pthread_mutex_unlock(&fsh_hotpatch_lock);
      return;
    }
    fsh_hotpatch_entries = grown;
    fsh_hotpatch_cap = next_cap;
  }
  fsh_hotpatch_entries[fsh_hotpatch_count].name = name;
  fsh_hotpatch_entries[fsh_hotpatch_count].slot = slot;
  fsh_hotpatch_count++;
  pthread_mutex_unlock(&fsh_hotpatch_lock);
}

int32_t fsh_rt_hotpatch_apply(const char *dylib_path) {
  if (!dylib_path || dylib_path[0] == '\0') return -1;
  // Intentionally retain loaded patch libraries for the lifetime of the dev process so active
  // frames on any thread never execute unmapped code after a swap.
  void *handle = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
  if (!handle) {
    const char *err = dlerror();
    fprintf(stderr, "[fishc] hotpatch dlopen failed for %s: %s\n",
      dylib_path, err ? err : "unknown error");
    fflush(stderr);
    return -1;
  }
  int32_t patched = 0;
  pthread_mutex_lock(&fsh_hotpatch_lock);
  for (size_t i = 0; i < fsh_hotpatch_count; i++) {
    void *sym = dlsym(handle, fsh_hotpatch_entries[i].name);
    if (sym != NULL) {
      __atomic_store_n(fsh_hotpatch_entries[i].slot, sym, __ATOMIC_RELEASE);
      patched++;
    }
  }
  pthread_mutex_unlock(&fsh_hotpatch_lock);
  return patched;
}

static void fsh_hotpatch_on_sigusr1(int sig) {
  (void)sig;
  int saved = errno;
  if (fsh_hotpatch_pipe[1] >= 0) {
    unsigned char byte = 1;
    ssize_t ignored = write(fsh_hotpatch_pipe[1], &byte, 1);
    (void)ignored;
  }
  errno = saved;
}

static int fsh_hotpatch_read_file(const char *path, char *buf, size_t cap) {
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  size_t n = fread(buf, 1, cap - 1, f);
  fclose(f);
  buf[n] = '\0';
  while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) {
    buf[--n] = '\0';
  }
  return n > 0;
}

static void fsh_hotpatch_write_ack(const char *control_path, const char *applied) {
  size_t len = strlen(control_path);
  char *ack = (char *)malloc(len + 16);
  char *tmp = (char *)malloc(len + 16);
  if (!ack || !tmp) {
    free(ack);
    free(tmp);
    return;
  }
  snprintf(ack, len + 16, "%s.ack", control_path);
  snprintf(tmp, len + 16, "%s.ack.tmp", control_path);
  FILE *f = fopen(tmp, "w");
  if (f) {
    fprintf(f, "%s\n", applied);
    fclose(f);
    rename(tmp, ack);
  }
  free(ack);
  free(tmp);
}

static void *fsh_hotpatch_watcher(void *unused) {
  (void)unused;
  char last[4096];
  char current[4096];
  last[0] = '\0';
  for (;;) {
    if (fsh_hotpatch_pipe[0] >= 0) {
      struct pollfd pfd;
      pfd.fd = fsh_hotpatch_pipe[0];
      pfd.events = POLLIN;
      pfd.revents = 0;
      int ready = poll(&pfd, 1, 50);
      if (ready > 0 && (pfd.revents & POLLIN)) {
        unsigned char sink[64];
        while (read(fsh_hotpatch_pipe[0], sink, sizeof sink) > 0) {}
      }
    } else {
      usleep(50000);
    }
    if (!fsh_hotpatch_control) continue;
    if (fsh_hotpatch_read_file(fsh_hotpatch_control, current, sizeof current)) {
      if (strcmp(current, last) != 0) {
        int32_t count = fsh_rt_hotpatch_apply(current);
        if (count >= 0) {
          strncpy(last, current, sizeof last - 1);
          last[sizeof last - 1] = '\0';
          fsh_hotpatch_write_ack(fsh_hotpatch_control, last);
        }
      }
    }
  }
  return NULL;
}

static void fsh_hotpatch_start_once(void) {
  const char *env = getenv("FISH_HOTPATCH_FILE");
  if (!env || env[0] == '\0') return;
  fsh_hotpatch_control = strdup(env);
  if (!fsh_hotpatch_control) return;
  if (pipe(fsh_hotpatch_pipe) == 0) {
    for (int i = 0; i < 2; i++) {
      int fl = fcntl(fsh_hotpatch_pipe[i], F_GETFL, 0);
      if (fl >= 0) fcntl(fsh_hotpatch_pipe[i], F_SETFL, fl | O_NONBLOCK);
      int fdfl = fcntl(fsh_hotpatch_pipe[i], F_GETFD, 0);
      if (fdfl >= 0) fcntl(fsh_hotpatch_pipe[i], F_SETFD, fdfl | FD_CLOEXEC);
    }
  }
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fsh_hotpatch_on_sigusr1;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  sigaction(SIGUSR1, &sa, NULL);
  pthread_t t;
  if (pthread_create(&t, NULL, fsh_hotpatch_watcher, NULL) == 0) {
    pthread_detach(t);
  }
}

void fsh_rt_hotpatch_init(void) {
  pthread_once(&fsh_hotpatch_init_once, fsh_hotpatch_start_once);
}

#else

void fsh_rt_hotpatch_register(const char *name, void **slot) {
  (void)name;
  (void)slot;
}

int32_t fsh_rt_hotpatch_apply(const char *dylib_path) {
  (void)dylib_path;
  return -1;
}

void fsh_rt_hotpatch_init(void) {}

#endif
