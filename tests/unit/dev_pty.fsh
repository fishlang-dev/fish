// `fishc dev` PTY capture, window size forwarding, and ANSI stripping for the dashboard.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { HOST_C, stripAnsi, usePty } from "../../src/dev.fsh";
import { read, removed, same, scratch, write } from "./support.fsh";

test("usePty enables PTY only when output is a terminal on POSIX platforms", () => {
  assert(usePty(true, "darwin") === true, "macOS tty");
  assert(usePty(true, "linux") === true, "Linux tty");
  assert(usePty(false, "darwin") === false, "macOS pipe or file");
  assert(usePty(false, "linux") === false, "Linux pipe or file");
  assert(usePty(true, "win32") === false, "Windows tty");
  assert(usePty(false, "win32") === false, "Windows pipe");
});

test("stripAnsi removes CSI, OSC, 8-bit CSI, and ESC sequences cleanly", () => {
  same(stripAnsi("plain log line"), "plain log line", "plain text");
  same(stripAnsi("\x1b[31mred\x1b[0m"), "red", "basic SGR color");
  same(
    stripAnsi("\x1b[1;38;5;208mwarn\x1b[0m: ready"),
    "warn: ready",
    "256-color SGR",
  );
  same(stripAnsi("\x1b[?25lcursor\x1b[?25h"), "cursor", "private mode CSI");
  same(
    stripAnsi("\x1b]8;;https://example.com\x07link\x1b]8;;\x07"),
    "link",
    "OSC with BEL terminator",
  );
  same(
    stripAnsi("\x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\"),
    "link",
    "OSC with ST terminator",
  );
  same(stripAnsi("\x9b32mgreen\x9b0m"), "green", "8-bit CSI");
  same(stripAnsi("Cześć ⛔"), "Cześć ⛔", "UTF-8 with 0x9b continuation bytes");
  same(stripAnsi("\x1b(Bhello"), "hello", "charset ESC sequence");
  same(stripAnsi("tail\x1b[31"), "tail", "truncated CSI");
  same(stripAnsi("tail\x1b"), "tail", "trailing ESC");
});

// C test harness compiled with HOST_C to exercise real PTY capture, window size propagation,
// SIGWINCH resize forwarding, ANSI preservation on the terminal, ANSI stripping in dashboard state,
// and unchanged pipe behavior when stdout/stderr are not terminals.
const HARNESS_C = String.raw`
#if !defined(_WIN32) && !defined(__wasi__)
#include <sys/wait.h>

static int run_child_mode(const char *mode, const char *state_path, const char *ctrl_path) {
  capture();
  control = strdup(ctrl_path);
  loaded = strdup("");
  pthread_t wt;
  pthread_create(&wt, NULL, watch_control, NULL);
  pthread_detach(wt);

  int tty1 = isatty(1) ? 1 : 0;
  int tty2 = isatty(2) ? 1 : 0;
  struct winsize ws;
  memset(&ws, 0, sizeof ws);
  int has_sz = (ioctl(1, TIOCGWINSZ, &ws) == 0);

  if (strcmp(mode, "pty") == 0) {
    printf("\x1b[32mhello color\x1b[0m\n");
    printf("\x1b[34mCze\xc5\x9b\xc4\x87 \xe2\x9b\x94\x1b[0m\n");
    printf("\xc2\x9b" "32mcsi8\xc2\x9b" "0m\n");
    fprintf(stderr, "\x1b[31mpanicked at demo.fsh:42\x1b[0m\n");
    printf("READY %d %d %u %u\n", tty1, tty2, has_sz ? ws.ws_col : 0, has_sz ? ws.ws_row : 0);
    fflush(stdout);
    fflush(stderr);

    for (int i = 0; i < 200; i++) {
      struct winsize cur;
      if (ioctl(1, TIOCGWINSZ, &cur) == 0 && cur.ws_col == 99 && cur.ws_row == 31) {
        printf("RESIZED %u %u\n", cur.ws_col, cur.ws_row);
        fflush(stdout);
        break;
      }
      usleep(10000);
    }
  } else {
    printf("plain pipe line\n");
    printf("PIPE %d %d\n", tty1, tty2);
    fflush(stdout);
  }

  usleep(50000);
  char *state = fishdev_host_state();
  FILE *f = fopen(state_path, "w");
  if (f != NULL && state != NULL) {
    fputs(state, f);
    fclose(f);
  }
  free(state);
  return 0;
}

static int run_pty_driver(const char *self, const char *state_path, const char *ctrl_path, const char *out_path) {
  int master = posix_openpt(O_RDWR | O_NOCTTY);
  if (master < 0 || grantpt(master) != 0 || unlockpt(master) != 0) return 2;
  char slave_path[256];
#ifdef __linux__
  if (ptsname_r(master, slave_path, sizeof slave_path) != 0) { close(master); return 3; }
#else
  const char *name = ptsname(master);
  if (name == NULL || strlen(name) + 1 > sizeof slave_path) { close(master); return 3; }
  memcpy(slave_path, name, strlen(name) + 1);
#endif
  struct winsize ws;
  memset(&ws, 0, sizeof ws);
  ws.ws_col = 132;
  ws.ws_row = 43;
  (void)ioctl(master, TIOCSWINSZ, &ws);

  pid_t pid = fork();
  if (pid < 0) { close(master); return 4; }
  if (pid == 0) {
    close(master);
    setsid();
    int slave = open(slave_path, O_RDWR | O_NOCTTY);
    if (slave < 0) _exit(126);
    (void)ioctl(slave, TIOCSCTTY, 0);
    (void)ioctl(slave, TIOCSWINSZ, &ws);
    dup2(slave, 0);
    dup2(slave, 1);
    dup2(slave, 2);
    if (slave > 2) close(slave);
    execl(self, self, "pty", state_path, ctrl_path, (char *)NULL);
    _exit(127);
  }

  fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK);
  char captured[16384];
  captured[0] = 0;
  size_t total = 0;
  int sent_resize = 0;
  int eof = 0;
  for (int iter = 0; iter < 400; iter++) {
    struct pollfd pfd;
    pfd.fd = master;
    pfd.events = POLLIN;
    pfd.revents = 0;
    if (!eof && poll(&pfd, 1, 20) > 0) {
      ssize_t n = read(master, captured + total, sizeof captured - 1 - total);
      if (n > 0) {
        total += (size_t)n;
        captured[total] = 0;
      } else if (n == 0 || (n < 0 && errno == EIO)) {
        eof = 1;
      }
    } else if (eof) {
      usleep(10000);
    }
    if (!sent_resize && strstr(captured, "READY 1 1 132 43") != NULL) {
      ws.ws_col = 99;
      ws.ws_row = 31;
      (void)ioctl(master, TIOCSWINSZ, &ws);
      kill(-pid, SIGWINCH);
      sent_resize = 1;
    }
    int status = 0;
    if (waitpid(pid, &status, WNOHANG) == pid) {
      for (;;) {
        ssize_t n = read(master, captured + total, sizeof captured - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
        captured[total] = 0;
      }
      close(master);
      FILE *out = fopen(out_path, "wb");
      if (out != NULL) {
        fwrite(captured, 1, total, out);
        fclose(out);
      }
      return WIFEXITED(status) ? WEXITSTATUS(status) : 5;
    }
  }
  fprintf(stderr, "pty driver timed out (sent_resize=%d, eof=%d, total=%zu): %s\n", sent_resize, eof, total, captured);
  kill(-pid, SIGKILL);
  waitpid(pid, NULL, 0);
  close(master);
  return 6;
}

int main(int argc, char **argv) {
  if (argc >= 5 && strcmp(argv[1], "driver") == 0) {
    return run_pty_driver(argv[0], argv[2], argv[3], argv[4]);
  }
  if (argc >= 4) {
    return run_child_mode(argv[1], argv[2], argv[3]);
  }
  return 1;
}
#else
int main(void) { return 0; }
#endif
`;

test("HOST_C uses PTY on terminal output with color, window resize, and clean dashboard logs, and keeps pipe mode unchanged", () => {
  if (process.platform === "win32") return;
  const dir = scratch("fish-dev-pty-");
  const srcPath = join(dir, "harness.c");
  const binPath = join(dir, "harness");
  const ctrlPath = join(dir, "control");
  const ptyStatePath = join(dir, "pty-state.json");
  const ptyOutPath = join(dir, "pty-out.txt");
  const pipeStatePath = join(dir, "pipe-state.json");

  write(srcPath, HOST_C + "\n" + HARNESS_C);
  write(ctrlPath, "");

  const linkFlags =
    process.platform === "darwin" ? ["-lpthread"] : ["-lpthread", "-ldl"];
  const cc = spawnSync("clang", [srcPath, "-o", binPath, ...linkFlags], {
    cwd: dir,
  });
  const dec = new TextDecoder();
  const ccStatus = cc.status ?? -1;
  assert(
    ccStatus === 0,
    `clang failed (${ccStatus}): ${dec.decode(cc.stderr)}`,
  );

  // 1. Real PTY mode: isTTY true, ANSI color preserved on terminal, initial size 132x43,
  //    SIGWINCH resize to 99x31 forwarded, dashboard JSON has ANSI stripped.
  const ptyRun = spawnSync(
    binPath,
    ["driver", ptyStatePath, ctrlPath, ptyOutPath],
    { cwd: dir },
  );
  const ptyStatus = ptyRun.status ?? -1;
  assert(
    ptyStatus === 0,
    `pty driver failed with ${ptyStatus}: ${dec.decode(ptyRun.stderr)}`,
  );
  const ptyOut = read(ptyOutPath);
  assert(
    ptyOut.includes("READY 1 1 132 43"),
    `expected isTTY=1 and initial 132x43 in PTY output:\n${ptyOut}`,
  );
  assert(
    ptyOut.includes("RESIZED 99 31"),
    `expected SIGWINCH resize 99x31 in PTY output:\n${ptyOut}`,
  );
  assert(
    ptyOut.includes("\x1b[32mhello color\x1b[0m"),
    `expected ANSI color preserved on terminal output:\n${ptyOut}`,
  );

  const ptyState = read(ptyStatePath);
  assert(
    ptyState.includes('"text":"hello color"'),
    `expected stripped log line in dashboard state:\n${ptyState}`,
  );
  assert(
    ptyState.includes('"text":"Cześć ⛔"'),
    `expected multi-byte UTF-8 with 0x9b bytes preserved in dashboard state:\n${ptyState}`,
  );
  assert(
    ptyState.includes('"text":"csi8"'),
    `expected UTF-8 U+009B CSI stripped cleanly without orphan byte in dashboard state:\n${ptyState}`,
  );
  assert(
    ptyState.includes('"text":"panicked at demo.fsh:42"'),
    `expected stripped panic line in dashboard state:\n${ptyState}`,
  );
  assert(
    !ptyState.includes("\\u001b"),
    `expected no raw ANSI escape codes in dashboard state:\n${ptyState}`,
  );

  // 2. Pipe mode (non-TTY): isTTY false, output unchanged.
  const pipeRun = spawnSync(binPath, ["pipe", pipeStatePath, ctrlPath], {
    cwd: dir,
  });
  const pipeStatus = pipeRun.status ?? -1;
  assert(pipeStatus === 0, `pipe run failed with ${pipeStatus}`);
  const pipeOut = dec.decode(pipeRun.stdout);
  assert(
    pipeOut.includes("PIPE 0 0\n"),
    `expected isTTY=0 in pipe mode:\n${pipeOut}`,
  );
  assert(
    pipeOut.includes("plain pipe line\n"),
    `expected plain output unchanged in pipe mode:\n${pipeOut}`,
  );
  const pipeState = read(pipeStatePath);
  assert(
    pipeState.includes('"text":"plain pipe line"'),
    `expected pipe log in dashboard state:\n${pipeState}`,
  );

  removed(dir);
});
