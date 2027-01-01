import { renameSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawn, type ChildProcess } from "std:child_process";
import {
  changed,
  changes,
  contentsOf,
  exited,
  listening,
  SETTLE_MS,
  settled,
  shown,
  signalled,
  snapshot,
  stopped,
  watchedFiles,
  type Signals,
} from "./watch.fsh";

// One build of the handlers: whether it built, the files it read or looked for, the shapes of the
// state it keeps, one per line, and its routes as "GET /path", for the dashboard.
export type Handlers = {
  built: boolean;
  loaded: string[];
  shapes: string;
  routes: string[];
};
// What `fishc dev` runs: the entry, its scratch directory, which holds the host, the handlers and
// the control file, and the two builds. `handlers` builds the library at the path it is given.
export type Developing = {
  entry: string;
  dir: string;
  manifest?: string;
  host: () => boolean;
  handlers: (out: string) => Handlers;
  done: () => void;
};

const SHAPE = "; fsh.devstate ";

// The shapes of the state a build of the handlers keeps across loads, as codegen marks them.
export function stateShapes(ir: string): string {
  let shapes = new Set<string>();
  let at = ir.indexOf(SHAPE);
  while (at >= 0) {
    const end = ir.indexOf("\n", at);
    shapes.add(
      ir.slice(at + (SHAPE.length as i64), end < 0 ? (ir.length as i64) : end),
    );
    at = ir.indexOf(SHAPE, at + 1);
  }
  let sorted = [...shapes];
  sorted.sort();
  return sorted.join("\n");
}

// Whether `fishc dev` should attach a pseudo-terminal for a stream: only when the parent stream
// is a terminal and the platform supports POSIX PTYs (macOS and Linux).
export function usePty(
  isTty: boolean,
  platform: string = process.platform,
): boolean {
  return isTty && platform !== "win32";
}

// Removes ANSI escape sequences (CSI, 8-bit CSI, OSC, and ESC sequences) so dashboard logs stay
// readable when the terminal stream carries styled output.
export function stripAnsi(text: string): string {
  const n = text.length;
  let out = "";
  let runStart: usize = 0;
  let i: usize = 0;
  while (i < n) {
    const c = text.charCodeAt(i) as i64;
    if (c === 0x1b) {
      if (i > runStart) out += text.slice(runStart as i64, i as i64);
      i++;
      if (i >= n) {
        runStart = i;
        break;
      }
      const next = text.charCodeAt(i) as i64;
      if (next === 0x5b) {
        i++;
        while (i < n) {
          const b = text.charCodeAt(i) as i64;
          if (b >= 0x30 && b <= 0x3f) i++;
          else break;
        }
        while (i < n) {
          const b = text.charCodeAt(i) as i64;
          if (b >= 0x20 && b <= 0x2f) i++;
          else break;
        }
        if (i < n) {
          const b = text.charCodeAt(i) as i64;
          if (b >= 0x40 && b <= 0x7e) i++;
        }
      } else if (next === 0x5d) {
        i++;
        while (i < n) {
          const b = text.charCodeAt(i) as i64;
          i++;
          if (b === 0x07) break;
          if (b === 0x1b && i < n && (text.charCodeAt(i) as i64) === 0x5c) {
            i++;
            break;
          }
        }
      } else {
        while (i < n) {
          const b = text.charCodeAt(i) as i64;
          if (b >= 0x20 && b <= 0x2f) i++;
          else break;
        }
        if (i < n) {
          const b = text.charCodeAt(i) as i64;
          if (b >= 0x30 && b <= 0x7e) i++;
        }
      }
      runStart = i;
      continue;
    }
    if (c === 0x9b) {
      if (i > runStart) out += text.slice(runStart as i64, i as i64);
      i++;
      while (i < n) {
        const b = text.charCodeAt(i) as i64;
        if (b >= 0x30 && b <= 0x3f) i++;
        else break;
      }
      while (i < n) {
        const b = text.charCodeAt(i) as i64;
        if (b >= 0x20 && b <= 0x2f) i++;
        else break;
      }
      if (i < n) {
        const b = text.charCodeAt(i) as i64;
        if (b >= 0x40 && b <= 0x7e) i++;
      }
      runStart = i;
      continue;
    }
    i++;
  }
  if (runStart === 0) return text;
  if (n > runStart) out += text.slice(runStart as i64, n as i64);
  return out;
}

// The host's whole program: it loads what `control` names, and serves.
export function hostSource(control: string): string {
  return `async function main(): Promise<void> throws IoError {\n  await __devHost(${JSON.stringify(control)});\n}\n`;
}

// The dashboard's page, served at /_fishc by the host. It reads /_fishc/state once a second.
const DASHBOARD_PAGE = String.raw`<!doctype html>
<html><head><meta charset="utf-8"><title>fishc dev</title>
<style>
body{font:13px ui-monospace,Menlo,monospace;margin:16px;color:#111;background:#fafafa}
h1{font-size:16px;margin:0 0 12px}h2{font-size:14px;margin:18px 0 6px}
pre,table{background:#fff;border:1px solid #ddd;margin:0}
pre{padding:8px;white-space:pre-wrap;max-height:360px;overflow:auto}
table{border-collapse:collapse;width:100%}td,th{border:1px solid #ddd;padding:4px 6px;text-align:left;vertical-align:top}
th{background:#f0f0f0}.err{color:#b00}.none{color:#777}
</style></head><body>
<h1>fishc dev</h1>
<h2>Last panic</h2><pre id="panic" class="none">none</pre>
<h2>Routes</h2><table><tbody id="routes"></tbody></table>
<h2>Logs</h2><pre id="logs"></pre>
<h2>Traces</h2><table><thead><tr><th>Time</th><th>Trace</th><th>Span</th><th>Took</th><th>Attributes</th></tr></thead><tbody id="spans"></tbody></table>
<h2>Tasks</h2><table><thead><tr><th>ID</th><th>State</th><th>Age</th><th>Polls</th><th>Awaiting</th><th>Name</th><th>Spawned at</th></tr></thead><tbody id="tasks"></tbody></table>
<script>
function el(id){return document.getElementById(id);}
function time(ms){return new Date(ms).toLocaleTimeString();}
function row(body,cells){var tr=document.createElement("tr");cells.forEach(function(c){var td=document.createElement("td");td.textContent=c;tr.appendChild(td);});body.appendChild(tr);}
var SPAN=/^span (\S+) (\S+) <- (\S+) ("(?:[^"\\]|\\.)*") (\S+ms) ?(.*)$/;
function tick(){fetch("/_fishc/state",{cache:"no-store"}).then(function(r){return r.json();}).then(function(s){
var p=el("panic");p.textContent=s.panic?time(s.panic.at)+"\n"+s.panic.text:"none";p.className=s.panic?"err":"none";
var routes=el("routes");routes.textContent="";s.routes.forEach(function(r){row(routes,[r]);});
if(s.routes.length===0)row(routes,["no routes known while compiling"]);
var logs=el("logs"),bottom=logs.scrollTop+logs.clientHeight>=logs.scrollHeight-4;logs.textContent="";
s.logs.forEach(function(l){var span=document.createElement("span");if(l.err)span.className="err";span.textContent=time(l.at)+" "+l.text+"\n";logs.appendChild(span);});
if(bottom)logs.scrollTop=logs.scrollHeight;
var spans=el("spans");spans.textContent="";s.spans.slice().reverse().forEach(function(l){var m=SPAN.exec(l.text);
if(m)row(spans,[time(l.at),m[1].slice(0,8),JSON.parse(m[4]),m[5],m[6]]);else row(spans,[time(l.at),"","",l.text,""]);});
var tasks=el("tasks");tasks.textContent="";s.tasks.forEach(function(t){row(tasks,[String(t.id),t.state,t.ageMs+"ms",String(t.polls),t.awaiting||"-",t.name||"-",t.spawnSite||"-"]);});
}).catch(function(){}).then(function(){setTimeout(tick,1000);});}
tick();
</script></body></html>
`;

// What the host hands each load of the handlers, laid out alike on both sides.
const HOST_TABLE = String.raw`#include <stdint.h>
typedef struct fishdev_host {
  int64_t (*next)(void *load);
  const char *(*request)(int64_t job);
  void (*reply)(int64_t job, const uint8_t *bytes, int64_t length);
  void (*listen)(void *load, const char *hostname, int64_t port);
  void *(*state)(const char *key, int64_t index);
  void (*keep)(const char *key, int64_t index, void *block);
} fishdev_host;
`;

// The host's C half. A load is a library and the thread running its main; a job is one request
// waiting for its reply. Each load takes jobs from its own queue, and new jobs go to the load that
// called serve last. A load is never closed, so the code behind state it kept stays.
// ponytail: one lock and one condition for everything, and the control file polled every 100 ms;
// enough for one developer's requests.
export const HOST_C =
  "#ifdef __linux__\n#ifndef _GNU_SOURCE\n#define _GNU_SOURCE\n#endif\n#endif\n" +
  HOST_TABLE +
  String.raw`
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#if !defined(_WIN32) && !defined(__wasi__)
#include <poll.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <termios.h>
#endif

typedef struct job { char *request; char *reply; int done; struct job *next; } job;
typedef struct load { char *path; void *lib; job *head; job *tail; int serving; } load;
typedef struct kept { char *key; int64_t index; void *block; struct kept *next; } kept;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t moved = PTHREAD_COND_INITIALIZER;
static load *current;
static char *hostname;
static int64_t port = -1;
static char *control;
static char *loaded;
static kept *keeps;

static int64_t next_job(void *self) {
  load *l = self;
  pthread_mutex_lock(&lock);
  while (l->head == NULL) pthread_cond_wait(&moved, &lock);
  job *j = l->head;
  l->head = j->next;
  if (l->head == NULL) l->tail = NULL;
  pthread_mutex_unlock(&lock);
  return (int64_t)(intptr_t)j;
}

static const char *request_of(int64_t id) {
  return ((job *)(intptr_t)id)->request;
}

static void reply_to(int64_t id, const uint8_t *bytes, int64_t length) {
  job *j = (job *)(intptr_t)id;
  char *text = malloc((size_t)length + 1);
  memcpy(text, bytes, (size_t)length);
  text[length] = 0;
  pthread_mutex_lock(&lock);
  j->reply = text;
  j->done = 1;
  pthread_cond_broadcast(&moved);
  pthread_mutex_unlock(&lock);
}

static void listening(void *self, const char *name, int64_t at) {
  load *l = self;
  pthread_mutex_lock(&lock);
  int first = current == NULL;
  int moved_away = !first && (at != port || strcmp(name, hostname) != 0);
  if (first) {
    hostname = strdup(name);
    port = at;
  }
  current = l;
  l->serving = 1;
  pthread_cond_broadcast(&moved);
  pthread_mutex_unlock(&lock);
  if (moved_away) fprintf(stderr, "[fishc] serve now names %s:%lld, but the host keeps listening where it started; restart fishc dev to move it\n", name, (long long)at);
  if (!first) fprintf(stderr, "[fishc] reloaded the handlers; connections and state were kept\n");
}

static void *state_of(const char *key, int64_t index) {
  void *found = NULL;
  pthread_mutex_lock(&lock);
  for (kept *k = keeps; k != NULL; k = k->next)
    if (k->index == index && strcmp(k->key, key) == 0) found = k->block;
  pthread_mutex_unlock(&lock);
  return found;
}

static void keep(const char *key, int64_t index, void *block) {
  kept *k = calloc(1, sizeof *k);
  k->key = strdup(key);
  k->index = index;
  k->block = block;
  pthread_mutex_lock(&lock);
  k->next = keeps;
  keeps = k;
  pthread_mutex_unlock(&lock);
}

static const fishdev_host host = { next_job, request_of, reply_to, listening, state_of, keep };

// The dashboard's view of the output: the host's fds 1 and 2, which the handlers share, go through
// a pseudo-terminal when the original fd is a terminal (on macOS and Linux) so isTTY stays true,
// styled text keeps its color, and window resizes are forwarded; otherwise they go through pipes
// unchanged. Each line is passed on verbatim to where the fd went, and kept without ANSI color
// codes for the dashboard, the last LINES of them; a span line from the console exporter fishc dev
// turned on is kept apart and not passed on. A line starting "panicked at" begins the last panic,
// and lines within 100 ms after it are its reason and backtrace, since a panic writes them at once.
// ponytail: output still in a pipe or pty when the process dies by a signal is lost.
#define LINES 500
typedef struct line { int64_t at; int err; char *text; } line;
static pthread_mutex_t logging = PTHREAD_MUTEX_INITIALIZER;
static line logs[LINES];
static int64_t logged;
static line spans[LINES];
static int64_t spanned;
static char *panic_text;
static int64_t panic_at;
static int quiet_spans;
static int original[3] = { -1, -1, -1 };
static int readers[3] = { -1, -1, -1 };
static char pending[3][4096];
static size_t pending_length[3];
#if !defined(_WIN32) && !defined(__wasi__)
static int pty_fd[3] = { -1, -1, -1 };
static struct winsize last_ws[3];
static int has_ws[3];
static int winch_pipe[2] = { -1, -1 };

static void on_winch(int sig) {
  (void)sig;
  if (winch_pipe[1] >= 0) {
    int saved = errno;
    char b = 1;
    (void)!write(winch_pipe[1], &b, 1);
    errno = saved;
  }
}

static void sync_winsize(void) {
  for (int fd = 1; fd <= 2; fd++) {
    if (pty_fd[fd] < 0 || original[fd] < 0) continue;
    struct winsize ws;
    if (ioctl(original[fd], TIOCGWINSZ, &ws) != 0) continue;
    if (!has_ws[fd] ||
        ws.ws_row != last_ws[fd].ws_row ||
        ws.ws_col != last_ws[fd].ws_col ||
        ws.ws_xpixel != last_ws[fd].ws_xpixel ||
        ws.ws_ypixel != last_ws[fd].ws_ypixel) {
      if (ioctl(pty_fd[fd], TIOCSWINSZ, &ws) == 0) {
        last_ws[fd] = ws;
        has_ws[fd] = 1;
      }
    }
  }
}

static int open_pty_pair(int orig_fd, int *out_master, int *out_slave) {
  int master = -1;
#ifdef __linux__
  master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
  if (master < 0 && errno == EINVAL) master = posix_openpt(O_RDWR | O_NOCTTY);
#else
  master = posix_openpt(O_RDWR | O_NOCTTY);
#endif
  if (master < 0) return -1;
  if (fcntl(master, F_SETFD, FD_CLOEXEC) < 0 ||
      grantpt(master) != 0 ||
      unlockpt(master) != 0) {
    close(master);
    return -1;
  }
  char slave_path[256];
#ifdef __linux__
  if (ptsname_r(master, slave_path, sizeof slave_path) != 0) {
    close(master);
    return -1;
  }
#else
  const char *name = ptsname(master);
  if (name == NULL || strlen(name) + 1 > sizeof slave_path) {
    close(master);
    return -1;
  }
  memcpy(slave_path, name, strlen(name) + 1);
#endif
  int slave = open(slave_path, O_RDWR | O_NOCTTY);
  if (slave < 0) {
    close(master);
    return -1;
  }
  // Keep raw output bytes through the intermediate PTY; original[fd] is the real terminal and
  // already performs output post-processing such as ONLCR.
  struct termios t;
  if (tcgetattr(slave, &t) == 0) {
    t.c_oflag &= ~(tcflag_t)OPOST;
    t.c_lflag &= ~(tcflag_t)ECHO;
    (void)tcsetattr(slave, TCSANOW, &t);
  }
  struct winsize ws;
  if (ioctl(orig_fd, TIOCGWINSZ, &ws) == 0) {
    (void)ioctl(master, TIOCSWINSZ, &ws);
  }
  *out_master = master;
  *out_slave = slave;
  return 0;
}
#endif

static size_t strip_ansi(const char *in, size_t n, char *out) {
  size_t r = 0, w = 0;
  while (r < n) {
    unsigned char c = (unsigned char)in[r];
    if (c == 0x1b) {
      r++;
      if (r >= n) break;
      unsigned char next = (unsigned char)in[r];
      if (next == '[') {
        r++;
        while (r < n && (unsigned char)in[r] >= 0x30 && (unsigned char)in[r] <= 0x3f) r++;
        while (r < n && (unsigned char)in[r] >= 0x20 && (unsigned char)in[r] <= 0x2f) r++;
        if (r < n && (unsigned char)in[r] >= 0x40 && (unsigned char)in[r] <= 0x7e) r++;
      } else if (next == ']') {
        r++;
        while (r < n) {
          unsigned char oc = (unsigned char)in[r++];
          if (oc == 0x07) break;
          if (oc == 0x1b && r < n && in[r] == '\\') { r++; break; }
        }
      } else {
        while (r < n && (unsigned char)in[r] >= 0x20 && (unsigned char)in[r] <= 0x2f) r++;
        if (r < n && (unsigned char)in[r] >= 0x30 && (unsigned char)in[r] <= 0x7e) r++;
      }
      continue;
    }
    if (c == 0xc2 && r + 1 < n && (unsigned char)in[r + 1] == 0x9b) {
      r += 2;
      while (r < n && (unsigned char)in[r] >= 0x30 && (unsigned char)in[r] <= 0x3f) r++;
      while (r < n && (unsigned char)in[r] >= 0x20 && (unsigned char)in[r] <= 0x2f) r++;
      if (r < n && (unsigned char)in[r] >= 0x40 && (unsigned char)in[r] <= 0x7e) r++;
      continue;
    }
    out[w++] = (char)c;
    r++;
  }
  return w;
}

static int64_t now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int begins(const char *text, size_t n, const char *prefix) {
  size_t k = strlen(prefix);
  return n >= k && memcmp(text, prefix, k) == 0;
}

static int holds(const char *text, size_t n, const char *needle) {
  size_t k = strlen(needle);
  for (size_t i = 0; i + k <= n; i++) if (memcmp(text + i, needle, k) == 0) return 1;
  return 0;
}

static void keep_line(line *ring, int64_t *count, int err, const char *text, size_t n) {
  line *l = &ring[*count % LINES];
  free(l->text);
  l->text = strndup(text, n);
  l->at = now_ms();
  l->err = err;
  (*count)++;
}

static void pass_on(int fd, const char *text, size_t n) {
  while (n > 0) {
    ssize_t w = write(original[fd], text, n);
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return;
    text += w;
    n -= (size_t)w;
  }
}

// One line of fd's output without its newline; ended says whether it had one. Holds logging.
static void take(int fd, const char *text, size_t n, int ended) {
  char clean_buf[4096];
  const char *clean = text;
  size_t clean_n = n;
  if (n <= sizeof clean_buf) {
    clean_n = strip_ansi(text, n, clean_buf);
    clean = clean_buf;
  }
  int span = begins(clean, clean_n, "span ");
  // The dashboard's own requests are left out of what it shows.
  if (span && holds(clean, clean_n, "url.path=\"/_fishc")) return;
  int64_t now = now_ms();
  if (span) keep_line(spans, &spanned, 0, clean, clean_n);
  else keep_line(logs, &logged, fd == 2, clean, clean_n);
  if (!span && fd == 2 && begins(clean, clean_n, "panicked at ")) {
    free(panic_text);
    panic_text = strndup(clean, clean_n);
    panic_at = now;
  } else if (!span && fd == 2 && panic_text != NULL && now - panic_at < 100 && strlen(panic_text) < 16384) {
    size_t had = strlen(panic_text);
    char *more = realloc(panic_text, had + clean_n + 2);
    if (more != NULL) {
      more[had] = '\n';
      memcpy(more + had + 1, clean, clean_n);
      more[had + clean_n + 1] = 0;
      panic_text = more;
    }
  }
  if (span && quiet_spans) return;
  pass_on(fd, text, n);
  if (ended) pass_on(fd, "\n", 1);
}

static void feed(int fd, const char *bytes, size_t n) {
  for (size_t i = 0; i < n; i++) {
    if (bytes[i] == '\n') {
      take(fd, pending[fd], pending_length[fd], 1);
      pending_length[fd] = 0;
      continue;
    }
    if (pending_length[fd] == sizeof pending[fd]) {
      take(fd, pending[fd], pending_length[fd], 0);
      pending_length[fd] = 0;
    }
    pending[fd][pending_length[fd]++] = bytes[i];
  }
}

static void *pump(void *given) {
  int fd = (int)(intptr_t)given;
  char buffer[4096];
  for (;;) {
    ssize_t n = read(readers[fd], buffer, sizeof buffer);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return NULL;
    pthread_mutex_lock(&logging);
    feed(fd, buffer, (size_t)n);
    pthread_mutex_unlock(&logging);
  }
}

// At exit, what the pipes still hold is passed on, and the fds go back to where they went.
static void drain(void) {
  fflush(stdout);
  fflush(stderr);
  pthread_mutex_lock(&logging);
  for (int fd = 1; fd <= 2; fd++) {
    if (readers[fd] < 0) continue;
    fcntl(readers[fd], F_SETFL, fcntl(readers[fd], F_GETFL) | O_NONBLOCK);
    char buffer[4096];
    ssize_t n;
    while ((n = read(readers[fd], buffer, sizeof buffer)) > 0) feed(fd, buffer, (size_t)n);
    if (pending_length[fd] > 0) take(fd, pending[fd], pending_length[fd], 0);
    pending_length[fd] = 0;
    dup2(original[fd], fd);
  }
  pthread_mutex_unlock(&logging);
}

static void capture(void) {
  const char *quiet = getenv("FISHC_DEV_SPANS");
  quiet_spans = quiet != NULL && strcmp(quiet, "quiet") == 0;
  fflush(stdout);
  fflush(stderr);
#if !defined(_WIN32) && !defined(__wasi__)
  int any_pty = 0;
#endif
  for (int fd = 1; fd <= 2; fd++) {
    int reader = -1;
    int writer = -1;
    int is_pty = 0;
#if !defined(_WIN32) && !defined(__wasi__)
    if (isatty(fd) && open_pty_pair(fd, &reader, &writer) == 0) {
      is_pty = 1;
    }
#endif
    if (!is_pty) {
      int ends[2];
      if (pipe(ends) != 0) continue;
      fcntl(ends[0], F_SETFD, FD_CLOEXEC);
      reader = ends[0];
      writer = ends[1];
    }
    original[fd] = dup(fd);
    fcntl(original[fd], F_SETFD, FD_CLOEXEC);
    dup2(writer, fd);
    close(writer);
    readers[fd] = reader;
#if !defined(_WIN32) && !defined(__wasi__)
    if (is_pty) {
      pty_fd[fd] = reader;
      any_pty = 1;
      struct winsize ws;
      if (ioctl(original[fd], TIOCGWINSZ, &ws) == 0) {
        last_ws[fd] = ws;
        has_ws[fd] = 1;
      }
    }
#endif
    pthread_t t;
    pthread_create(&t, NULL, pump, (void *)(intptr_t)fd);
    pthread_detach(t);
  }
#if !defined(_WIN32) && !defined(__wasi__)
  if (any_pty && pipe(winch_pipe) == 0) {
    fcntl(winch_pipe[0], F_SETFD, FD_CLOEXEC);
    fcntl(winch_pipe[1], F_SETFD, FD_CLOEXEC);
    fcntl(winch_pipe[0], F_SETFL, fcntl(winch_pipe[0], F_GETFL) | O_NONBLOCK);
    fcntl(winch_pipe[1], F_SETFL, fcntl(winch_pipe[1], F_GETFL) | O_NONBLOCK);
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = on_winch;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESTART;
    sigaction(SIGWINCH, &sa, NULL);
  }
#endif
  // A pipe would make stdout fully buffered, holding the app's logs back.
  setvbuf(stdout, NULL, _IOLBF, 0);
  atexit(drain);
}

typedef struct text { char *data; size_t length; size_t room; } text;

static void put(text *t, const char *bytes, size_t n) {
  if (t->length + n + 1 > t->room) {
    size_t room = t->room == 0 ? 4096 : t->room;
    while (room < t->length + n + 1) room *= 2;
    char *grown = realloc(t->data, room);
    if (grown == NULL) return;
    t->data = grown;
    t->room = room;
  }
  memcpy(t->data + t->length, bytes, n);
  t->length += n;
  t->data[t->length] = 0;
}

static void puts_to(text *t, const char *s) {
  put(t, s, strlen(s));
}

static void json_string(text *t, const char *s) {
  put(t, "\"", 1);
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
    char escaped[8];
    if (*p == '"' || *p == '\\') {
      escaped[0] = '\\';
      escaped[1] = (char)*p;
      put(t, escaped, 2);
    } else if (*p == '\n') {
      put(t, "\\n", 2);
    } else if (*p < 0x20) {
      snprintf(escaped, sizeof escaped, "\\u%04x", *p);
      put(t, escaped, 6);
    } else put(t, (const char *)p, 1);
  }
  put(t, "\"", 1);
}

static char *whole_file(const char *path) {
  FILE *f = fopen(path, "r");
  if (f == NULL) return NULL;
  text t = { NULL, 0, 0 };
  char buffer[4096];
  size_t n;
  while ((n = fread(buffer, 1, sizeof buffer, f)) > 0) put(&t, buffer, n);
  fclose(f);
  return t.data;
}

static void ring_json(text *t, line *ring, int64_t count, int with_stream) {
  puts_to(t, "[");
  int64_t first = count > LINES ? count - LINES : 0;
  for (int64_t i = first; i < count; i++) {
    line *l = &ring[i % LINES];
    char head[64];
    snprintf(head, sizeof head, "%s{\"at\":%lld,", i > first ? "," : "", (long long)l->at);
    puts_to(t, head);
    if (with_stream) puts_to(t, l->err ? "\"err\":true," : "\"err\":false,");
    puts_to(t, "\"text\":");
    json_string(t, l->text);
    puts_to(t, "}");
  }
  puts_to(t, "]");
}

// The dashboard's page, which fishc dev writes beside the control file.
char *fishdev_host_page(void) {
  text path = { NULL, 0, 0 };
  puts_to(&path, control);
  puts_to(&path, ".html");
  char *page = whole_file(path.data);
  free(path.data);
  return page != NULL ? page : strdup("fishc dev: the dashboard's page is missing\n");
}

// What the dashboard shows, as JSON: the serving load's routes, written beside its library, and
// its tasks, from its own runtime; then the output kept, and the last panic.
char *fishdev_host_state(void) {
  pthread_mutex_lock(&lock);
  load *l = current;
  pthread_mutex_unlock(&lock);
  text t = { NULL, 0, 0 };
  puts_to(&t, "{\"routes\":");
  char *routes = NULL;
  if (l != NULL) {
    text path = { NULL, 0, 0 };
    puts_to(&path, l->path);
    puts_to(&path, ".routes");
    routes = whole_file(path.data);
    free(path.data);
  }
  puts_to(&t, routes != NULL && routes[0] == '[' ? routes : "[]");
  free(routes);
  char *(*tasks_of)(void) = l != NULL && l->lib != NULL ? (char *(*)(void))dlsym(l->lib, "fsh_rt_tasks_json") : NULL;
  char *tasks = tasks_of != NULL ? tasks_of() : NULL;
  puts_to(&t, ",\"tasks\":");
  puts_to(&t, tasks != NULL ? tasks : "[]");
  free(tasks);
  pthread_mutex_lock(&logging);
  puts_to(&t, ",\"panic\":");
  if (panic_text == NULL) puts_to(&t, "null");
  else {
    char head[64];
    snprintf(head, sizeof head, "{\"at\":%lld,\"text\":", (long long)panic_at);
    puts_to(&t, head);
    json_string(&t, panic_text);
    puts_to(&t, "}");
  }
  puts_to(&t, ",\"logs\":");
  ring_json(&t, logs, logged, 1);
  puts_to(&t, ",\"spans\":");
  ring_json(&t, spans, spanned, 0);
  pthread_mutex_unlock(&logging);
  puts_to(&t, "}");
  return t.data;
}

static void *run(void *self) {
  load *l = self;
  void *lib = dlopen(l->path, RTLD_NOW | RTLD_LOCAL);
  l->lib = lib;
  if (lib == NULL) {
    fprintf(stderr, "[fishc] can't load the handlers: %s\n", dlerror());
    if (port < 0) exit(1);
    return NULL;
  }
  void (*attach)(const fishdev_host *, void *) = (void (*)(const fishdev_host *, void *))dlsym(lib, "fishdev_attach");
  int (*entry)(int, char **) = (int (*)(int, char **))dlsym(lib, "main");
  if (attach == NULL || entry == NULL) {
    fprintf(stderr, "[fishc] the handlers at %s have no entry\n", l->path);
    if (port < 0) exit(1);
    return NULL;
  }
  attach(&host, l);
  static char name[] = "fishc-dev";
  static char *argv[] = { name, NULL };
  entry(1, argv);
  if (l->serving) return NULL;
  if (port < 0) {
    fprintf(stderr, "[fishc] the program ended without calling serve\n");
    exit(1);
  }
  fprintf(stderr, "[fishc] the new handlers ended without calling serve; the server keeps the last ones\n");
  return NULL;
}

// The handlers' main runs on a thread of its own, with a main thread's stack.
static void start_load(char *path) {
  load *l = calloc(1, sizeof *l);
  l->path = path;
  pthread_attr_t attrs;
  pthread_attr_init(&attrs);
  pthread_attr_setstacksize(&attrs, 8 << 20);
  pthread_t t;
  pthread_create(&t, &attrs, run, l);
  pthread_detach(t);
  pthread_attr_destroy(&attrs);
}

static char *read_control(void) {
  FILE *f = fopen(control, "r");
  if (f == NULL) return NULL;
  char buffer[4096];
  size_t n = fread(buffer, 1, sizeof buffer - 1, f);
  fclose(f);
  buffer[n] = 0;
  while (n > 0 && buffer[n - 1] == '\n') buffer[--n] = 0;
  return n == 0 ? NULL : strdup(buffer);
}

// fishc dev renames the control file into place, so a read sees one whole path. The host ends
// when fishc dev does, which leaves it to another parent.
static void *watch_control(void *unused) {
  (void)unused;
  pid_t parent = getppid();
  for (;;) {
#if !defined(_WIN32) && !defined(__wasi__)
    if (winch_pipe[0] >= 0) {
      struct pollfd pfd;
      pfd.fd = winch_pipe[0];
      pfd.events = POLLIN;
      pfd.revents = 0;
      if (poll(&pfd, 1, 100) > 0 && (pfd.revents & POLLIN)) {
        char sink[64];
        while (read(winch_pipe[0], sink, sizeof sink) > 0) {}
      }
      sync_winsize();
    } else {
      usleep(100000);
    }
#else
    usleep(100000);
#endif
    if (getppid() != parent) exit(0);
    char *path = read_control();
    if (path == NULL || strcmp(path, loaded) == 0) {
      free(path);
      continue;
    }
    free(loaded);
    loaded = strdup(path);
    start_load(path);
  }
  return NULL;
}

int64_t fishdev_host_start(const char *file) {
  capture();
  control = strdup(file);
  char *path = read_control();
  if (path == NULL) return 1;
  loaded = strdup(path);
  start_load(path);
  pthread_t t;
  pthread_create(&t, NULL, watch_control, NULL);
  pthread_detach(t);
  return 0;
}

int64_t fishdev_host_port(void) {
  pthread_mutex_lock(&lock);
  while (port < 0) pthread_cond_wait(&moved, &lock);
  int64_t p = port;
  pthread_mutex_unlock(&lock);
  return p;
}

const char *fishdev_host_hostname(void) {
  return hostname;
}

char *fishdev_host_call(const char *request) {
  job *j = calloc(1, sizeof *j);
  j->request = strdup(request);
  pthread_mutex_lock(&lock);
  load *l = current;
  if (l->tail != NULL) l->tail->next = j;
  else l->head = j;
  l->tail = j;
  pthread_cond_broadcast(&moved);
  while (!j->done) pthread_cond_wait(&moved, &lock);
  pthread_mutex_unlock(&lock);
  char *reply = j->reply;
  free(j->request);
  free(j);
  return reply;
}

void fishdev_host_free(char *text) {
  free(text);
}
`;

// Fish --lib glue for the handlers side of `fishc dev`: tracks per-key state indices and
// forwards calls through the attached host table.
export const HANDLERS_FISH = String.raw`@c
class FishDevHost {
  next: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  request: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  reply: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  listen: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  state: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  keep: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
}

@c
class FishDevCounted {
  key: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  count: i64 = 0;
  next: MutPtr<u8> = unsafe { nullPtr<u8>() };
}

declare function calloc(n: usize, size: usize): MutPtr<u8>;
declare function strcmp(a: Ptr<u8>, b: Ptr<u8>): i32;
declare function fishdev_call_next(host: Ptr<FishDevHost>, self: Ptr<u8>): i64;
declare function fishdev_call_request(host: Ptr<FishDevHost>, job: i64): Ptr<u8>;
declare function fishdev_call_reply(host: Ptr<FishDevHost>, job: i64, bytes: Ptr<u8>, length: i64): void;
declare function fishdev_call_listen(host: Ptr<FishDevHost>, self: Ptr<u8>, hostname: Ptr<u8>, port: i64): void;
declare function fishdev_call_state(host: Ptr<FishDevHost>, key: Ptr<u8>, index: i64): MutPtr<u8>;
declare function fishdev_call_keep(host: Ptr<FishDevHost>, key: Ptr<u8>, index: i64, block: MutPtr<u8>): void;

const _fishdev_host = new Atomic<usize>(0);
const _fishdev_self = new Atomic<usize>(0);
const _fishdev_counts = new Atomic<usize>(0);
const _fishdev_spin = new Atomic<i32>(0);

export function fishdev_h_attach(given: Ptr<FishDevHost>, load: Ptr<u8>): void {
  _fishdev_host.store(unsafe { given as usize });
  _fishdev_self.store(unsafe { load as usize });
}

// FishDevCounted layout on 64-bit: key(0), count(8), next(16).
function _fishdev_index_of(key: Ptr<u8>, asking: i32): i64 {
  while (_fishdev_spin.exchange(1) !== 0) {}
  let curAddr = _fishdev_counts.load();
  let foundAddr: usize = 0;
  while (curAddr !== 0) {
    const c: MutPtr<u8> = unsafe { curAddr as MutPtr<u8> };
    const k = unsafe { (c.offset(0) as Ptr<Ptr<u8>>).read() };
    if (unsafe { strcmp(k, key) } === 0) {
      foundAddr = curAddr;
      break;
    }
    curAddr = unsafe { (c.offset(16) as Ptr<usize>).read() };
  }
  let n: i64 = 0;
  if (foundAddr === 0) {
    const raw = unsafe { calloc(1, 24) };
    const initial: i64 = asking !== 0 ? 1 : 0;
    unsafe {
      (raw.offset(0) as MutPtr<Ptr<u8>>).write(key);
      (raw.offset(8) as MutPtr<i64>).write(initial);
      (raw.offset(16) as MutPtr<usize>).write(_fishdev_counts.load());
    }
    _fishdev_counts.store(unsafe { raw as usize });
    n = initial;
  } else {
    const c: MutPtr<u8> = unsafe { foundAddr as MutPtr<u8> };
    let count = unsafe { (c.offset(8) as Ptr<i64>).read() };
    if (asking !== 0) count = count + 1;
    unsafe { (c.offset(8) as MutPtr<i64>).write(count) };
    n = count;
  }
  _fishdev_spin.store(0);
  return n;
}

export function fishdev_h_state(key: Ptr<u8>): MutPtr<u8> {
  const host: Ptr<FishDevHost> = unsafe { _fishdev_host.load() as Ptr<FishDevHost> };
  return unsafe { fishdev_call_state(host, key, _fishdev_index_of(key, 1)) };
}

export function fishdev_h_keep(key: Ptr<u8>, block: MutPtr<u8>): void {
  const host: Ptr<FishDevHost> = unsafe { _fishdev_host.load() as Ptr<FishDevHost> };
  unsafe { fishdev_call_keep(host, key, _fishdev_index_of(key, 0), block) };
}

export function fishdev_h_next(): i64 {
  const host: Ptr<FishDevHost> = unsafe { _fishdev_host.load() as Ptr<FishDevHost> };
  const self: Ptr<u8> = unsafe { _fishdev_self.load() as Ptr<u8> };
  return unsafe { fishdev_call_next(host, self) };
}

export function fishdev_h_request(job: i64): Ptr<u8> {
  const host: Ptr<FishDevHost> = unsafe { _fishdev_host.load() as Ptr<FishDevHost> };
  return unsafe { fishdev_call_request(host, job) };
}

export function fishdev_h_reply(job: i64, bytes: Ptr<u8>, length: i64): void {
  const host: Ptr<FishDevHost> = unsafe { _fishdev_host.load() as Ptr<FishDevHost> };
  unsafe { fishdev_call_reply(host, job, bytes, length) };
}

export function fishdev_h_listen(hostname: Ptr<u8>, port: i64): void {
  const host: Ptr<FishDevHost> = unsafe { _fishdev_host.load() as Ptr<FishDevHost> };
  const self: Ptr<u8> = unsafe { _fishdev_self.load() as Ptr<u8> };
  unsafe { fishdev_call_listen(host, self, hostname, port) };
}
`;

// Fish --lib glue for the host side of `fishc dev`: C-ABI entry points, ANSI stripping, and
// @c structs for jobs, loads, kept state, and dashboard log entries. OS-level POSIX PTY/termios
// and pthread primitives live in the paired platform shim.
export const HOST_FISH = String.raw`@c
class FishDevHostTable {
  next: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  request: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  reply: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  listen: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  state: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  keep: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
}

@c
class FishDevJob {
  request: MutPtr<u8> = unsafe { nullPtr<u8>() };
  reply: MutPtr<u8> = unsafe { nullPtr<u8>() };
  done: i32 = 0;
  next: MutPtr<u8> = unsafe { nullPtr<u8>() };
}

@c
class FishDevKept {
  key: MutPtr<u8> = unsafe { nullPtr<u8>() };
  index: i64 = 0;
  block: MutPtr<u8> = unsafe { nullPtr<u8>() };
  next: MutPtr<u8> = unsafe { nullPtr<u8>() };
}

declare function free(p: MutPtr<u8>): void;
declare function fishdev_os_start(file: Ptr<u8>): i64;
declare function fishdev_os_port(): i64;
declare function fishdev_os_hostname(): Ptr<u8>;
declare function fishdev_os_call(request: Ptr<u8>): MutPtr<u8>;
declare function fishdev_os_page(): MutPtr<u8>;
declare function fishdev_os_state(): MutPtr<u8>;

export function fishdev_strip_ansi(input: Ptr<u8>, n: usize, out: MutPtr<u8>): usize {
  let r: usize = 0;
  let w: usize = 0;
  while (r < n) {
    const c = unsafe { input.offset(r as i64).read() };
    if (c === 0x1b) {
      r += 1;
      if (r >= n) break;
      const next = unsafe { input.offset(r as i64).read() };
      if (next === 0x5b) {
        r += 1;
        while (r < n) {
          const b = unsafe { input.offset(r as i64).read() };
          if (b >= 0x30 && b <= 0x3f) r += 1;
          else break;
        }
        while (r < n) {
          const b = unsafe { input.offset(r as i64).read() };
          if (b >= 0x20 && b <= 0x2f) r += 1;
          else break;
        }
        if (r < n) {
          const b = unsafe { input.offset(r as i64).read() };
          if (b >= 0x40 && b <= 0x7e) r += 1;
        }
      } else if (next === 0x5d) {
        r += 1;
        while (r < n) {
          const oc = unsafe { input.offset(r as i64).read() };
          r += 1;
          if (oc === 0x07) break;
          if (oc === 0x1b && r < n && unsafe { input.offset(r as i64).read() } === 0x5c) {
            r += 1;
            break;
          }
        }
      } else {
        while (r < n) {
          const b = unsafe { input.offset(r as i64).read() };
          if (b >= 0x20 && b <= 0x2f) r += 1;
          else break;
        }
        if (r < n) {
          const b = unsafe { input.offset(r as i64).read() };
          if (b >= 0x30 && b <= 0x7e) r += 1;
        }
      }
      continue;
    }
    if (c === 0xc2 && r + 1 < n && unsafe { input.offset((r + 1) as i64).read() } === 0x9b) {
      r += 2;
      while (r < n) {
        const b = unsafe { input.offset(r as i64).read() };
        if (b >= 0x30 && b <= 0x3f) r += 1;
        else break;
      }
      while (r < n) {
        const b = unsafe { input.offset(r as i64).read() };
        if (b >= 0x20 && b <= 0x2f) r += 1;
        else break;
      }
      if (r < n) {
        const b = unsafe { input.offset(r as i64).read() };
        if (b >= 0x40 && b <= 0x7e) r += 1;
      }
      continue;
    }
    unsafe { out.offset(w as i64).write(c) };
    w += 1;
    r += 1;
  }
  return w;
}

export function fishdev_glue_start(file: Ptr<u8>): i64 {
  return unsafe { fishdev_os_start(file) };
}

export function fishdev_glue_port(): i64 {
  return unsafe { fishdev_os_port() };
}

export function fishdev_glue_hostname(): Ptr<u8> {
  return unsafe { fishdev_os_hostname() };
}

export function fishdev_glue_call(request: Ptr<u8>): MutPtr<u8> {
  return unsafe { fishdev_os_call(request) };
}

export function fishdev_glue_free(text: MutPtr<u8>): void {
  if (unsafe { (text as usize) !== 0 }) unsafe { free(text) };
}

export function fishdev_glue_page(): MutPtr<u8> {
  return unsafe { fishdev_os_page() };
}

export function fishdev_glue_state(): MutPtr<u8> {
  return unsafe { fishdev_os_state() };
}
`;

// The handlers' C half: what std's dev section and codegen call, passed on to the host this load
// was attached to. The n-th state kept under a key in one load is the n-th kept under it in the
// first, so two StateRouters of one type each get their own back.
export const HANDLERS_C =
  HOST_TABLE +
  String.raw`
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

typedef struct counted { const char *key; int64_t count; struct counted *next; } counted;

static const fishdev_host *host;
static void *self;
static counted *counts;
static pthread_mutex_t counting = PTHREAD_MUTEX_INITIALIZER;

void fishdev_attach(const fishdev_host *given, void *load) {
  host = given;
  self = load;
}

// How many states this load has asked for under key, this one included when asking.
static int64_t index_of(const char *key, int asking) {
  pthread_mutex_lock(&counting);
  counted *c = counts;
  while (c != NULL && strcmp(c->key, key) != 0) c = c->next;
  if (c == NULL) {
    c = calloc(1, sizeof *c);
    c->key = key;
    c->next = counts;
    counts = c;
  }
  if (asking) c->count++;
  int64_t n = c->count;
  pthread_mutex_unlock(&counting);
  return n;
}

void *fishdev_state(const char *key) {
  return host->state(key, index_of(key, 1));
}

void fishdev_keep(const char *key, void *block) {
  host->keep(key, index_of(key, 0), block);
}

int64_t fishdev_next(void) {
  return host->next(self);
}

const char *fishdev_request(int64_t job) {
  return host->request(job);
}

void fishdev_reply(int64_t job, const uint8_t *bytes, int64_t length) {
  host->reply(job, bytes, length);
}

void fishdev_listen(const char *hostname, int64_t port) {
  host->listen(self, hostname, port);
}
`;

function note(text: string): void {
  console.error(`[fishc] ${text}`);
}

// Points the host at the handlers at `path`, through a file renamed into place.
/** @throws {IoError} */
function publish(control: string, path: string): void {
  writeFileSync(`${control}.next`, path);
  renameSync(`${control}.next`, control);
}

// The host's environment: this one, and with nowhere else for spans to go, the console exporter
// writing them for the dashboard, which keeps them off the terminal.
function hostEnv(): { [name: string]: string } {
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env) as [string, string][])
    env[k] = v;
  if (
    (process.env.OTEL_TRACES_EXPORTER ?? "") === "" &&
    (process.env.OTEL_EXPORTER_OTLP_ENDPOINT ?? "") === ""
  ) {
    env.OTEL_TRACES_EXPORTER = "console";
    env.FISHC_DEV_SPANS = "quiet";
  }
  return env;
}

// A server already sent SIGTERM is killed, as is every server on a second signal, so none outlives
// fishc dev.
async function quit(
  d: Ref<Developing>,
  s: Ref<Signals>,
  child: Ref<ChildProcess | undefined>,
  stopping: boolean,
): Promise<void> {
  const code: i64 = s.interrupt.aborted ? 130 : 143;
  if (child !== undefined) {
    if (stopping) child.kill("SIGKILL");
    const round = new AbortController();
    const ending = round.signal;
    const ended = await Promise.race([stopped(child), signalled(s, 2, ending)]);
    round.abort();
    if (ended.kind === "signal") {
      child.kill("SIGKILL");
      await child.exited;
    }
  }
  d.done();
  process.exit(code);
}

// Builds the host once and the handlers, then serves through the host, with its dashboard at /_fishc, building the handlers again
// each time a file they were built from changes and loading them into the running host: its
// listener, connections and kept state stay. A build that fails leaves the last handlers serving;
// one whose state has another shape restarts the host, saying so. Runs until SIGINT or SIGTERM.
// Single-command dev coordinator; file snapshots and rebuilds run sequentially between events.
@allow("blocking")
/** @throws {IoError} */
export async function develop(d: Developing): Promise<never> {
  const s = listening();
  const control = join(d.dir, "current");
  writeFileSync(`${control}.html`, DASHBOARD_PAGE);
  if (!d.host()) {
    note("the host didn't build");
    d.done();
    process.exit(1);
  }
  const suffix = process.platform === "darwin" ? "dylib" : "so";
  let n = 0;
  let files = watchedFiles([d.entry], d.manifest);
  let contents = snapshot(files);
  let child: ChildProcess | undefined = undefined;
  let shapes = "";
  let building = true;
  let because = "";
  let due: i64 | undefined = undefined;
  while (true) {
    if (building) {
      building = false;
      n++;
      // Read before building, so a save during the build still differs afterwards.
      const before = snapshot(files);
      const out = join(d.dir, `handlers-${n}.${suffix}`);
      const made = d.handlers(out);
      if (made.built)
        writeFileSync(`${out}.routes`, JSON.stringify(made.routes));
      let wanted: string[] = made.built ? [] : [...files];
      for (const f of made.loaded) wanted.push(f);
      wanted.push(d.entry);
      files = watchedFiles(wanted, d.manifest);
      let next = new Map<string, string | undefined>();
      for (const f of files)
        next.set(f, before.has(f) ? before.get(f) : contentsOf(f));
      contents = next;
      if (!made.built)
        note(
          child !== undefined
            ? "the server keeps the handlers that built last; waiting for changes"
            : "waiting for changes",
        );
      else if (child !== undefined && made.shapes === shapes) {
        publish(control, out);
        note(`reloading: ${because} changed`);
      } else {
        let interrupted = false;
        if (child !== undefined) {
          note(
            "the state's type changed, so the server restarts; its connections and state are dropped",
          );
          const stopping = new AbortController();
          const ending = stopping.signal;
          const ended = await Promise.race([
            stopped(child),
            signalled(s, 1, ending),
          ]);
          stopping.abort();
          interrupted = ended.kind === "signal";
        }
        if (interrupted) await quit(d, s, child, true);
        publish(control, out);
        child = spawn(join(d.dir, "host"), [], {
          stdio: ["inherit", "inherit", "inherit"],
          env: hostEnv(),
        });
        shapes = made.shapes;
      }
    }
    if (due === undefined && changed(contents) !== undefined)
      due = Date.now() + SETTLE_MS;
    const round = new AbortController();
    const ending = round.signal;
    const event = await Promise.race([
      changes(files, s, round),
      settled(due, s, ending),
      exited(child, s, ending),
      signalled(s, 1, ending),
    ]);
    round.abort();
    if (event.kind === "signal") await quit(d, s, child, false);
    if (event.kind === "change") due = Date.now() + SETTLE_MS;
    if (event.kind === "exited") {
      note(`the server exited with code ${event.code}; waiting for changes`);
      child = undefined;
    }
    if (event.kind !== "settled") continue;
    due = undefined;
    const file = changed(contents);
    if (file === undefined) continue;
    because = shown(file);
    building = true;
  }
}
