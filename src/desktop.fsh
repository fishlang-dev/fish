// `fishc build --app`: packages a Fish HTTP/JSX server with a native system webview host
// launcher (WKWebView on macOS, WebKitGTK on Linux, WebView2 on Windows).
// Host sources are generated into the build scratch or output directory so the compiler itself
// carries zero foreign source files and zero foreign function declarations.
import { basename } from "std:path";
import type { AppConfig, Manifest } from "./manifest.fsh";

export const DEFAULT_APP_WIDTH: i64 = 1024;
export const DEFAULT_APP_HEIGHT: i64 = 768;
export const DEFAULT_APP_RESIZABLE = true;

export type DesktopAppSpec = {
  name: string;
  title: string;
  identifier: string;
  version: string;
  width: i64;
  height: i64;
  resizable: boolean;
  icon?: string;
};

export type DesktopBundle = {
  spec: DesktopAppSpec;
  infoPlist: string;
  macosHostM: string;
  linuxHostC: string;
  linuxDesktopEntry: string;
  windowsHostCpp: string;
};

// Strips `.fsh` (or any extension) and sanitizes into a safe executable/bundle name.
export function sanitizeAppName(raw: string): string {
  const base = basename(raw).replace(/\.[^.]+$/, "");
  let out = "";
  for (const ch of base) {
    if (/^[A-Za-z0-9_-]$/.test(ch)) out += ch;
    else if (ch === " " || ch === ".") out += "-";
  }
  if (out === "" || !/^[A-Za-z]/.test(out)) return `fish-app${out === "" ? "" : `-${out}`}`;
  return out;
}

// Sanitizes a name into a reverse-DNS bundle identifier segment.
function sanitizeIdSegment(raw: string): string {
  let out = "";
  for (const ch of raw.toLowerCase()) {
    if (/^[a-z0-9-]$/.test(ch)) out += ch;
    else out += "-";
  }
  out = out.replace(/^-+/, "").replace(/-+$/, "");
  return out === "" ? "app" : out;
}

// Resolves `[app]` manifest metadata and package defaults into a concrete DesktopAppSpec.
export function resolveAppSpec(
  file: string,
  manifest: Ref<Manifest | undefined>,
): DesktopAppSpec {
  const rawName = manifest !== undefined ? manifest!.name : basename(file);
  const name = sanitizeAppName(rawName);
  const version = manifest !== undefined ? manifest!.version : "0.1.0";
  let title = name;
  let identifier = `dev.fishlang.${sanitizeIdSegment(name)}`;
  let width: i64 = DEFAULT_APP_WIDTH;
  let height: i64 = DEFAULT_APP_HEIGHT;
  let resizable = DEFAULT_APP_RESIZABLE;
  let icon: string | undefined = undefined;
  if (manifest !== undefined && manifest!.app !== undefined) {
    const cfg: Ref<AppConfig> = manifest!.app!;
    if (cfg.title !== undefined) title = cfg.title!;
    if (cfg.identifier !== undefined) identifier = cfg.identifier!;
    if (cfg.width !== undefined) width = cfg.width!;
    if (cfg.height !== undefined) height = cfg.height!;
    if (cfg.resizable !== undefined) resizable = cfg.resizable!;
    if (cfg.icon !== undefined) icon = cfg.icon!;
  }
  let spec: DesktopAppSpec = {
    name,
    title,
    identifier,
    version,
    width,
    height,
    resizable,
  };
  if (icon !== undefined) {
    spec.icon = icon!;
  }
  return spec;
}

// Escapes text for XML element content in Info.plist.
export function xmlEscape(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

// Escapes text for a double-quoted C/Objective-C/C++ string literal.
export function cEscape(text: string): string {
  let out = "";
  for (const ch of text) {
    if (ch === "\\") out += "\\\\";
    else if (ch === '"') out += '\\"';
    else if (ch === "\n") out += "\\n";
    else if (ch === "\r") out += "\\r";
    else if (ch === "\t") out += "\\t";
    else out += ch;
  }
  return out;
}

// Escapes text for XDG .desktop entry string values.
export function desktopEscape(text: string): string {
  let out = "";
  for (const ch of text) {
    if (ch === "\\") out += "\\\\";
    else if (ch === "\n") out += "\\n";
    else if (ch === "\r") out += "\\r";
    else if (ch === "\t") out += "\\t";
    else out += ch;
  }
  return out;
}

// Generates macOS `Contents/Info.plist` for the desktop `.app` bundle.
export function infoPlistOf(spec: Ref<DesktopAppSpec>): string {
  const iconEntry =
    spec.icon !== undefined
      ? `  <key>CFBundleIconFile</key>\n  <string>${xmlEscape(basename(spec.icon!))}</string>\n`
      : "";
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>${xmlEscape(spec.title)}</string>
  <key>CFBundleExecutable</key>
  <string>${xmlEscape(spec.name)}</string>
  <key>CFBundleIdentifier</key>
  <string>${xmlEscape(spec.identifier)}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${xmlEscape(spec.title)}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${xmlEscape(spec.version)}</string>
  <key>CFBundleVersion</key>
  <string>${xmlEscape(spec.version)}</string>
${iconEntry}  <key>LSMinimumSystemVersion</key>
  <string>12.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
`;
}

// Generates the macOS Objective-C WKWebView host launcher source.
// Owns OS thread 0 for NSApplication + WKWebView, spawns the sibling Fish HTTP/JSX server
// binary on ephemeral loopback (127.0.0.1:0) with a per-launch random token, waits for the
// FISH_APP_READY handshake, restricts all webview navigation and IPC strictly to the bound
// loopback origin, and terminates the child server cleanly on window close or app exit.
export function macosHostOf(spec: Ref<DesktopAppSpec>): string {
  const titleLit = cEscape(spec.title);
  const serverNameLit = cEscape(`${spec.name}-server`);
  const resizableFlag = spec.resizable ? 1 : 0;
  return `// Generated by fishc build --app for macOS (WKWebView).
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <mach-o/dyld.h>
#import <libgen.h>
#import <poll.h>
#import <pthread.h>
#import <signal.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>

static const char *FISH_APP_TITLE = "${titleLit}";
static const char *FISH_SERVER_BIN = "${serverNameLit}";
static const double FISH_APP_WIDTH = ${spec.width}.0;
static const double FISH_APP_HEIGHT = ${spec.height}.0;
static const int FISH_APP_RESIZABLE = ${resizableFlag};

static volatile sig_atomic_t g_child_pid = 0;

static void *drain_child_stdout(void *arg) {
  int fd = (int)(intptr_t)arg;
  char discard[4096];
  while (read(fd, discard, sizeof(discard)) > 0) {
    // Keep draining so child stdout writes never trigger SIGPIPE.
  }
  close(fd);
  return NULL;
}

static long long monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
}

static void stop_child_server(void) {
  pid_t pid = (pid_t)g_child_pid;
  if (pid <= 0) return;
  g_child_pid = 0;
  kill(pid, SIGTERM);
  for (int i = 0; i < 40; i++) {
    int status = 0;
    pid_t res = waitpid(pid, &status, WNOHANG);
    if (res == pid || res < 0) return;
    usleep(50000);
  }
  kill(pid, SIGKILL);
  int status = 0;
  waitpid(pid, &status, 0);
}

static void handle_signal(int sig) {
  (void)sig;
  stop_child_server();
  _exit(0);
}

static void generate_launch_token(char out[33]) {
  unsigned char bytes[16];
  arc4random_buf(bytes, sizeof(bytes));
  static const char hex[] = "0123456789abcdef";
  for (int i = 0; i < 16; i++) {
    out[i * 2] = hex[(bytes[i] >> 4) & 0x0f];
    out[i * 2 + 1] = hex[bytes[i] & 0x0f];
  }
  out[32] = '\\0';
}

static int parse_ready_port(const char *line) {
  const char *p = strstr(line, "FISH_APP_READY");
  if (p != NULL) {
    p += strlen("FISH_APP_READY");
    while (*p == ' ' || *p == '\\t' || *p == '=') p++;
    if (strncmp(p, "http://127.0.0.1:", 17) == 0) {
      int port = atoi(p + 17);
      if (port > 0 && port <= 65535) return port;
    }
    int port = atoi(p);
    if (port > 0 && port <= 65535) return port;
  }
  const char *url = strstr(line, "http://127.0.0.1:");
  if (url != NULL) {
    int port = atoi(url + 17);
    if (port > 0 && port <= 65535) return port;
  }
  return 0;
}

static int launch_fish_server(const char *token, int *out_port) {
  char exe_path[4096];
  uint32_t exe_size = (uint32_t)sizeof(exe_path);
  if (_NSGetExecutablePath(exe_path, &exe_size) != 0) {
    return -1;
  }
  char exe_copy[4096];
  strncpy(exe_copy, exe_path, sizeof(exe_copy) - 1);
  exe_copy[sizeof(exe_copy) - 1] = '\\0';
  char *dir = dirname(exe_copy);

  char server_path[4096];
  int n = snprintf(server_path, sizeof(server_path), "%s/%s", dir, FISH_SERVER_BIN);
  if (n <= 0 || (size_t)n >= sizeof(server_path)) {
    return -1;
  }

  int pipefd[2];
  if (pipe(pipefd) != 0) {
    return -1;
  }

  pid_t pid = fork();
  if (pid < 0) {
    close(pipefd[0]);
    close(pipefd[1]);
    return -1;
  }

  if (pid == 0) {
    close(pipefd[0]);
    dup2(pipefd[1], STDOUT_FILENO);
    close(pipefd[1]);
    setenv("FISH_APP_HOST", "127.0.0.1", 1);
    setenv("FISH_APP_PORT", "0", 1);
    setenv("FISH_APP_TOKEN", token, 1);
    char *argv[] = { server_path, NULL };
    execv(server_path, argv);
    _exit(127);
  }

  close(pipefd[1]);
  g_child_pid = pid;

  char buf[4096];
  size_t len = 0;
  int found_port = 0;
  long long deadline = monotonic_ms() + 10000LL;

  while (found_port == 0) {
    long long remaining = deadline - monotonic_ms();
    if (remaining <= 0) break;
    int wait_ms = remaining > 100 ? 100 : (int)remaining;
    struct pollfd pfd;
    pfd.fd = pipefd[0];
    pfd.events = POLLIN;
    int pr = poll(&pfd, 1, wait_ms);
    if (pr < 0) break;
    if (pr == 0) continue;
    if (pfd.revents & (POLLERR | POLLNVAL)) break;
    if (pfd.revents & (POLLIN | POLLHUP)) {
      if (len >= sizeof(buf) - 1) len = 0;
      ssize_t r = read(pipefd[0], buf + len, sizeof(buf) - 1 - len);
      if (r <= 0) break;
      len += (size_t)r;
      buf[len] = '\\0';
      char *nl = strchr(buf, '\\n');
      while (nl != NULL) {
        *nl = '\\0';
        int port = parse_ready_port(buf);
        if (port > 0) {
          found_port = port;
          break;
        }
        size_t rem = len - (size_t)(nl - buf + 1);
        memmove(buf, nl + 1, rem);
        len = rem;
        buf[len] = '\\0';
        nl = strchr(buf, '\\n');
      }
    }
  }

  if (found_port <= 0) {
    close(pipefd[0]);
    stop_child_server();
    return -1;
  }
  pthread_t drainer;
  if (pthread_create(&drainer, NULL, drain_child_stdout, (void *)(intptr_t)pipefd[0]) == 0) {
    pthread_detach(drainer);
  } else {
    close(pipefd[0]);
  }
  *out_port = found_port;
  return 0;
}

@interface FishAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, assign) int boundPort;
@property (nonatomic, copy) NSString *launchToken;
@end

@implementation FishAppDelegate

- (BOOL)isAllowedLoopbackURL:(NSURL *)url {
  if (url == nil) return NO;
  NSString *scheme = url.scheme.lowercaseString;
  NSString *host = url.host.lowercaseString;
  NSNumber *port = url.port;
  if (![scheme isEqualToString:@"http"]) return NO;
  if (![host isEqualToString:@"127.0.0.1"]) return NO;
  if (port == nil || port.intValue != self.boundPort) return NO;
  return YES;
}

- (BOOL)isAllowedOrigin:(WKSecurityOrigin *)origin {
  if (origin == nil) return NO;
  return [origin.protocol.lowercaseString isEqualToString:@"http"] &&
         [origin.host.lowercaseString isEqualToString:@"127.0.0.1"] &&
         origin.port == self.boundPort;
}

- (void)setupMainMenu {
  NSMenu *mainMenu = [[NSMenu alloc] init];
  NSMenuItem *appItem = [[NSMenuItem alloc] init];
  [mainMenu addItem:appItem];
  NSMenu *appMenu = [[NSMenu alloc] init];
  NSString *title = [NSString stringWithUTF8String:FISH_APP_TITLE];
  [appMenu addItemWithTitle:[NSString stringWithFormat:@"Quit %@", title]
                     action:@selector(terminate:)
              keyEquivalent:@"q"];
  appItem.submenu = appMenu;

  NSMenuItem *editItem = [[NSMenuItem alloc] init];
  [mainMenu addItem:editItem];
  NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
  [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
  [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
  [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
  [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
  editItem.submenu = editMenu;

  [NSApp setMainMenu:mainMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  (void)notification;
  [self setupMainMenu];

  NSWindowStyleMask mask =
      NSWindowStyleMaskTitled |
      NSWindowStyleMaskClosable |
      NSWindowStyleMaskMiniaturizable;
  if (FISH_APP_RESIZABLE) {
    mask |= NSWindowStyleMaskResizable;
  }

  NSRect frame = NSMakeRect(0, 0, FISH_APP_WIDTH, FISH_APP_HEIGHT);
  self.window = [[NSWindow alloc] initWithContentRect:frame
                                            styleMask:mask
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
  [self.window setTitle:[NSString stringWithUTF8String:FISH_APP_TITLE]];
  [self.window center];
  self.window.delegate = self;

  WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
  [config.userContentController addScriptMessageHandler:self name:@"fishApp"];

  self.webView = [[WKWebView alloc] initWithFrame:self.window.contentView.bounds
                                    configuration:config];
  self.webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  self.webView.navigationDelegate = self;
  [self.window setContentView:self.webView];

  NSString *urlString = [NSString stringWithFormat:@"http://127.0.0.1:%d/", self.boundPort];
  NSURL *url = [NSURL URLWithString:urlString];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
  [req setValue:self.launchToken forHTTPHeaderField:@"X-Fish-App-Token"];
  [self.webView loadRequest:req];

  [self.window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
  (void)webView;
  if ([self isAllowedLoopbackURL:navigationAction.request.URL]) {
    decisionHandler(WKNavigationActionPolicyAllow);
  } else {
    decisionHandler(WKNavigationActionPolicyCancel);
  }
}

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
  (void)userContentController;
  if (![self isAllowedOrigin:message.frameInfo.securityOrigin]) {
    return;
  }
  if ([message.body isKindOfClass:[NSDictionary class]]) {
    NSDictionary *dict = (NSDictionary *)message.body;
    NSString *action = dict[@"action"];
    if ([action isEqualToString:@"setTitle"] && [dict[@"title"] isKindOfClass:[NSString class]]) {
      [self.window setTitle:(NSString *)dict[@"title"]];
    } else if ([action isEqualToString:@"close"]) {
      [self.window close];
    }
  }
}

- (void)windowWillClose:(NSNotification *)notification {
  (void)notification;
  stop_child_server();
  [NSApp terminate:nil];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
  (void)notification;
  stop_child_server();
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
  (void)sender;
  return YES;
}

@end

int main(int argc, const char *argv[]) {
  (void)argc;
  (void)argv;
  @autoreleasepool {
    signal(SIGINT, handle_signal);
    signal(SIGTERM, handle_signal);
    atexit(stop_child_server);

    char token[33];
    generate_launch_token(token);

    int port = 0;
    if (launch_fish_server(token, &port) != 0) {
      fprintf(stderr, "%s: failed to start Fish server on loopback\\n", FISH_APP_TITLE);
      return 1;
    }

    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];

    FishAppDelegate *delegate = [[FishAppDelegate alloc] init];
    delegate.boundPort = port;
    delegate.launchToken = [NSString stringWithUTF8String:token];
    app.delegate = delegate;

    [app run];
    stop_child_server();
  }
  return 0;
}
`;
}

// Generates the Linux C WebKitGTK host launcher source.
export function linuxHostOf(spec: Ref<DesktopAppSpec>): string {
  const titleLit = cEscape(spec.title);
  const serverNameLit = cEscape(`${spec.name}-server`);
  const resizableFlag = spec.resizable ? "TRUE" : "FALSE";
  return `/* Generated by fishc build --app for Linux (WebKitGTK). */
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static const char *FISH_APP_TITLE = "${titleLit}";
static const char *FISH_SERVER_BIN = "${serverNameLit}";
static const int FISH_APP_WIDTH = ${spec.width};
static const int FISH_APP_HEIGHT = ${spec.height};
static const gboolean FISH_APP_RESIZABLE = ${resizableFlag};

static volatile sig_atomic_t g_child_pid = 0;
static char g_allowed_origin[64];

static void *drain_child_stdout(void *arg) {
  int fd = (int)(intptr_t)arg;
  char discard[4096];
  while (read(fd, discard, sizeof(discard)) > 0) {
    /* Keep draining so child stdout writes never trigger SIGPIPE. */
  }
  close(fd);
  return NULL;
}

static long long monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
}

static void stop_child_server(void) {
  pid_t pid = (pid_t)g_child_pid;
  if (pid <= 0) return;
  g_child_pid = 0;
  kill(pid, SIGTERM);
  for (int i = 0; i < 40; i++) {
    int status = 0;
    pid_t res = waitpid(pid, &status, WNOHANG);
    if (res == pid || res < 0) return;
    usleep(50000);
  }
  kill(pid, SIGKILL);
  int status = 0;
  waitpid(pid, &status, 0);
}

static void handle_signal(int sig) {
  (void)sig;
  stop_child_server();
  _exit(0);
}

static int generate_launch_token(char out[33]) {
  unsigned char bytes[16];
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd < 0) return -1;
  size_t got = 0;
  while (got < sizeof(bytes)) {
    ssize_t n = read(fd, bytes + got, sizeof(bytes) - got);
    if (n < 0) {
      if (errno == EINTR) continue;
      close(fd);
      return -1;
    }
    if (n == 0) {
      close(fd);
      return -1;
    }
    got += (size_t)n;
  }
  close(fd);
  static const char hex[] = "0123456789abcdef";
  for (int i = 0; i < 16; i++) {
    out[i * 2] = hex[(bytes[i] >> 4) & 0x0f];
    out[i * 2 + 1] = hex[bytes[i] & 0x0f];
  }
  out[32] = '\\0';
  return 0;
}

static int parse_ready_port(const char *line) {
  const char *p = strstr(line, "FISH_APP_READY");
  if (p != NULL) {
    p += strlen("FISH_APP_READY");
    while (*p == ' ' || *p == '\\t' || *p == '=') p++;
    if (strncmp(p, "http://127.0.0.1:", 17) == 0) {
      int port = atoi(p + 17);
      if (port > 0 && port <= 65535) return port;
    }
    int port = atoi(p);
    if (port > 0 && port <= 65535) return port;
  }
  const char *url = strstr(line, "http://127.0.0.1:");
  if (url != NULL) {
    int port = atoi(url + 17);
    if (port > 0 && port <= 65535) return port;
  }
  return 0;
}

static int launch_fish_server(const char *token, int *out_port) {
  char exe_path[4096];
  ssize_t exe_len = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
  if (exe_len <= 0) return -1;
  exe_path[exe_len] = '\\0';
  char *dir = dirname(exe_path);

  char server_path[4096];
  int n = snprintf(server_path, sizeof(server_path), "%s/%s", dir, FISH_SERVER_BIN);
  if (n <= 0 || (size_t)n >= sizeof(server_path)) return -1;

  int pipefd[2];
  if (pipe(pipefd) != 0) return -1;

  pid_t pid = fork();
  if (pid < 0) {
    close(pipefd[0]);
    close(pipefd[1]);
    return -1;
  }
  if (pid == 0) {
    close(pipefd[0]);
    dup2(pipefd[1], STDOUT_FILENO);
    close(pipefd[1]);
    setenv("FISH_APP_HOST", "127.0.0.1", 1);
    setenv("FISH_APP_PORT", "0", 1);
    setenv("FISH_APP_TOKEN", token, 1);
    char *argv[] = { server_path, NULL };
    execv(server_path, argv);
    _exit(127);
  }

  close(pipefd[1]);
  g_child_pid = pid;

  char buf[4096];
  size_t len = 0;
  int found_port = 0;
  long long deadline = monotonic_ms() + 10000LL;

  while (found_port == 0) {
    long long remaining = deadline - monotonic_ms();
    if (remaining <= 0) break;
    int wait_ms = remaining > 100 ? 100 : (int)remaining;
    struct pollfd pfd;
    pfd.fd = pipefd[0];
    pfd.events = POLLIN;
    int pr = poll(&pfd, 1, wait_ms);
    if (pr < 0) break;
    if (pr == 0) continue;
    if (pfd.revents & (POLLERR | POLLNVAL)) break;
    if (pfd.revents & (POLLIN | POLLHUP)) {
      if (len >= sizeof(buf) - 1) len = 0;
      ssize_t r = read(pipefd[0], buf + len, sizeof(buf) - 1 - len);
      if (r <= 0) break;
      len += (size_t)r;
      buf[len] = '\\0';
      char *nl = strchr(buf, '\\n');
      while (nl != NULL) {
        *nl = '\\0';
        int port = parse_ready_port(buf);
        if (port > 0) {
          found_port = port;
          break;
        }
        size_t rem = len - (size_t)(nl - buf + 1);
        memmove(buf, nl + 1, rem);
        len = rem;
        buf[len] = '\\0';
        nl = strchr(buf, '\\n');
      }
    }
  }

  if (found_port <= 0) {
    close(pipefd[0]);
    stop_child_server();
    return -1;
  }
  pthread_t drainer;
  if (pthread_create(&drainer, NULL, drain_child_stdout, (void *)(intptr_t)pipefd[0]) == 0) {
    pthread_detach(drainer);
  } else {
    close(pipefd[0]);
  }
  *out_port = found_port;
  return 0;
}

static gboolean is_allowed_loopback_uri(const char *uri) {
  if (uri == NULL) return FALSE;
  size_t prefix_len = strlen(g_allowed_origin);
  if (strncmp(uri, g_allowed_origin, prefix_len) != 0) return FALSE;
  char next = uri[prefix_len];
  return next == '\\0' || next == '/' || next == '?' || next == '#';
}

static gboolean on_decide_policy(
    WebKitWebView *web_view,
    WebKitPolicyDecision *decision,
    WebKitPolicyDecisionType type,
    gpointer user_data) {
  (void)web_view;
  (void)user_data;
  if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION ||
      type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
    WebKitNavigationPolicyDecision *nav = WEBKIT_NAVIGATION_POLICY_DECISION(decision);
    WebKitNavigationAction *action = webkit_navigation_policy_decision_get_navigation_action(nav);
    WebKitURIRequest *req = webkit_navigation_action_get_request(action);
    const char *uri = webkit_uri_request_get_uri(req);
    if (!is_allowed_loopback_uri(uri)) {
      webkit_policy_decision_ignore(decision);
      return TRUE;
    }
  }
  return FALSE;
}

static void on_window_destroy(GtkWidget *widget, gpointer user_data) {
  (void)widget;
  (void)user_data;
  stop_child_server();
  gtk_main_quit();
}

int main(int argc, char *argv[]) {
  signal(SIGINT, handle_signal);
  signal(SIGTERM, handle_signal);
  atexit(stop_child_server);

  char token[33];
  if (generate_launch_token(token) != 0) {
    fprintf(stderr, "%s: failed to generate launch token from /dev/urandom\\n", FISH_APP_TITLE);
    return 1;
  }

  int port = 0;
  if (launch_fish_server(token, &port) != 0) {
    fprintf(stderr, "%s: failed to start Fish server on loopback\\n", FISH_APP_TITLE);
    return 1;
  }

  snprintf(g_allowed_origin, sizeof(g_allowed_origin), "http://127.0.0.1:%d", port);

  gtk_init(&argc, &argv);
  GtkWidget *window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_title(GTK_WINDOW(window), FISH_APP_TITLE);
  gtk_window_set_default_size(GTK_WINDOW(window), FISH_APP_WIDTH, FISH_APP_HEIGHT);
  gtk_window_set_resizable(GTK_WINDOW(window), FISH_APP_RESIZABLE);
  g_signal_connect(window, "destroy", G_CALLBACK(on_window_destroy), NULL);

  WebKitUserContentManager *manager = webkit_user_content_manager_new();
  webkit_user_content_manager_register_script_message_handler(manager, "fishApp");
  WebKitWebView *web_view = WEBKIT_WEB_VIEW(webkit_web_view_new_with_user_content_manager(manager));
  g_signal_connect(web_view, "decide-policy", G_CALLBACK(on_decide_policy), NULL);

  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(web_view));

  char start_url[96];
  snprintf(start_url, sizeof(start_url), "http://127.0.0.1:%d/", port);
  WebKitURIRequest *request = webkit_uri_request_new(start_url);
  SoupMessageHeaders *headers = webkit_uri_request_get_http_headers(request);
  if (headers != NULL) {
    soup_message_headers_append(headers, "X-Fish-App-Token", token);
  }
  webkit_web_view_load_request(web_view, request);
  g_object_unref(request);

  gtk_widget_show_all(window);
  gtk_main();
  stop_child_server();
  return 0;
}
`;
}

// Generates an XDG `.desktop` entry for Linux desktop bundles.
export function linuxDesktopEntryOf(spec: Ref<DesktopAppSpec>): string {
  const iconLine =
    spec.icon !== undefined
      ? `Icon=${desktopEscape(basename(spec.icon!))}\n`
      : "";
  return `[Desktop Entry]
Type=Application
Name=${desktopEscape(spec.title)}
Exec=${desktopEscape(spec.name)}
${iconLine}Terminal=false
Categories=Utility;
StartupWMClass=${desktopEscape(spec.identifier)}
`;
}

// Generates the Windows C++ Win32 + WebView2 host launcher source.
export function windowsHostOf(spec: Ref<DesktopAppSpec>): string {
  const titleLit = cEscape(spec.title);
  const serverNameLit = cEscape(`${spec.name}-server.exe`);
  const resizableFlag = spec.resizable ? 1 : 0;
  return `// Generated by fishc build --app for Windows (Win32 + WebView2).
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <bcrypt.h>
#include <wrl.h>
#include <WebView2.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#pragma comment(lib, "bcrypt.lib")

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

static const wchar_t *FISH_APP_TITLE = L"${titleLit}";
static const wchar_t *FISH_SERVER_BIN = L"${serverNameLit}";
static const int FISH_APP_WIDTH = ${spec.width};
static const int FISH_APP_HEIGHT = ${spec.height};
static const int FISH_APP_RESIZABLE = ${resizableFlag};

static HANDLE g_job = NULL;
static HANDLE g_child_process = NULL;
static ComPtr<ICoreWebView2Controller> g_controller;
static std::wstring g_allowed_origin;

static void stop_child_server() {
  if (g_child_process != NULL) {
    TerminateProcess(g_child_process, 0);
    WaitForSingleObject(g_child_process, 2000);
    CloseHandle(g_child_process);
    g_child_process = NULL;
  }
  if (g_job != NULL) {
    CloseHandle(g_job);
    g_job = NULL;
  }
}

static DWORD WINAPI drain_child_stdout(LPVOID arg) {
  HANDLE pipe = (HANDLE)arg;
  char discard[4096];
  DWORD bytes_read = 0;
  while (ReadFile(pipe, discard, sizeof(discard), &bytes_read, NULL) && bytes_read > 0) {
    // Keep draining so child stdout writes never hit ERROR_BROKEN_PIPE.
  }
  CloseHandle(pipe);
  return 0;
}

static bool generate_launch_token(std::wstring &out) {
  unsigned char bytes[16] = {0};
  NTSTATUS status = BCryptGenRandom(NULL, bytes, sizeof(bytes), BCRYPT_USE_SYSTEM_PREFERRED_RNG);
  if (!BCRYPT_SUCCESS(status)) {
    return false;
  }
  static const wchar_t hex[] = L"0123456789abcdef";
  out.clear();
  out.reserve(32);
  for (int i = 0; i < 16; i++) {
    out.push_back(hex[(bytes[i] >> 4) & 0x0f]);
    out.push_back(hex[bytes[i] & 0x0f]);
  }
  return true;
}

static int parse_ready_port(const char *line) {
  const char *p = std::strstr(line, "FISH_APP_READY");
  if (p != nullptr) {
    p += std::strlen("FISH_APP_READY");
    while (*p == ' ' || *p == '\\t' || *p == '=') p++;
    if (std::strncmp(p, "http://127.0.0.1:", 17) == 0) {
      int port = std::atoi(p + 17);
      if (port > 0 && port <= 65535) return port;
    }
    int port = std::atoi(p);
    if (port > 0 && port <= 65535) return port;
  }
  const char *url = std::strstr(line, "http://127.0.0.1:");
  if (url != nullptr) {
    int port = std::atoi(url + 17);
    if (port > 0 && port <= 65535) return port;
  }
  return 0;
}

static bool is_allowed_loopback_uri(const wchar_t *uri) {
  if (uri == nullptr) return false;
  std::wstring s(uri);
  if (s.rfind(g_allowed_origin, 0) != 0) return false;
  if (s.size() == g_allowed_origin.size()) return true;
  wchar_t next = s[g_allowed_origin.size()];
  return next == L'/' || next == L'?' || next == L'#';
}

static bool launch_fish_server(const std::wstring &token, int &out_port) {
  wchar_t exe_path[MAX_PATH];
  DWORD n = GetModuleFileNameW(NULL, exe_path, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) return false;
  std::wstring dir(exe_path);
  size_t slash = dir.find_last_of(L"\\\\/");
  if (slash != std::wstring::npos) dir = dir.substr(0, slash);
  std::wstring server_path = dir + L"\\\\" + FISH_SERVER_BIN;

  SetEnvironmentVariableW(L"FISH_APP_HOST", L"127.0.0.1");
  SetEnvironmentVariableW(L"FISH_APP_PORT", L"0");
  SetEnvironmentVariableW(L"FISH_APP_TOKEN", token.c_str());

  SECURITY_ATTRIBUTES sa = { sizeof(SECURITY_ATTRIBUTES), NULL, TRUE };
  HANDLE read_pipe = NULL, write_pipe = NULL;
  if (!CreatePipe(&read_pipe, &write_pipe, &sa, 0)) return false;
  SetHandleInformation(read_pipe, HANDLE_FLAG_INHERIT, 0);

  STARTUPINFOW si = {0};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdOutput = write_pipe;
  si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
  si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);

  PROCESS_INFORMATION pi = {0};
  std::wstring cmd = L"\\"" + server_path + L"\\"";
  BOOL created = CreateProcessW(server_path.c_str(), &cmd[0], NULL, NULL, TRUE,
                                CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
  // Clear token from host environment immediately so WebView2 child processes never inherit it.
  SetEnvironmentVariableW(L"FISH_APP_HOST", NULL);
  SetEnvironmentVariableW(L"FISH_APP_PORT", NULL);
  SetEnvironmentVariableW(L"FISH_APP_TOKEN", NULL);
  if (!created) {
    CloseHandle(read_pipe);
    CloseHandle(write_pipe);
    return false;
  }
  CloseHandle(write_pipe);
  CloseHandle(pi.hThread);
  g_child_process = pi.hProcess;

  g_job = CreateJobObjectW(NULL, NULL);
  if (g_job != NULL) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli = {0};
    jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(g_job, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli));
    AssignProcessToJobObject(g_job, g_child_process);
  }

  std::string accum;
  char chunk[512];
  DWORD bytes_read = 0;
  int found_port = 0;
  ULONGLONG deadline = GetTickCount64() + 10000ULL;
  while (found_port == 0 && GetTickCount64() < deadline) {
    DWORD avail = 0;
    if (!PeekNamedPipe(read_pipe, NULL, 0, NULL, &avail, NULL)) {
      break;
    }
    if (avail == 0) {
      if (WaitForSingleObject(g_child_process, 0) == WAIT_OBJECT_0) {
        break;
      }
      Sleep(25);
      continue;
    }
    DWORD to_read = avail < sizeof(chunk) - 1 ? avail : (DWORD)(sizeof(chunk) - 1);
    if (!ReadFile(read_pipe, chunk, to_read, &bytes_read, NULL) || bytes_read == 0) {
      break;
    }
    chunk[bytes_read] = '\\0';
    if (accum.size() + bytes_read > 65536) {
      accum.clear();
    }
    accum.append(chunk, bytes_read);
    size_t pos = accum.find('\\n');
    while (pos != std::string::npos) {
      std::string line = accum.substr(0, pos);
      accum.erase(0, pos + 1);
      int port = parse_ready_port(line.c_str());
      if (port > 0) {
        found_port = port;
        break;
      }
      pos = accum.find('\\n');
    }
  }
  if (found_port <= 0) {
    CloseHandle(read_pipe);
    stop_child_server();
    return false;
  }
  HANDLE drainer = CreateThread(NULL, 0, drain_child_stdout, read_pipe, 0, NULL);
  if (drainer != NULL) {
    CloseHandle(drainer);
  } else {
    CloseHandle(read_pipe);
  }
  out_port = found_port;
  return true;
}

static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
  switch (msg) {
    case WM_SIZE:
      if (g_controller != nullptr) {
        RECT bounds;
        GetClientRect(hwnd, &bounds);
        g_controller->put_Bounds(bounds);
      }
      return 0;
    case WM_DESTROY:
      stop_child_server();
      PostQuitMessage(0);
      return 0;
  }
  return DefWindowProcW(hwnd, msg, wParam, lParam);
}

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE, PWSTR, int nCmdShow) {
  CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  std::wstring token;
  if (!generate_launch_token(token)) {
    CoUninitialize();
    return 1;
  }
  int port = 0;
  if (!launch_fish_server(token, port)) {
    return 1;
  }
  g_allowed_origin = L"http://127.0.0.1:" + std::to_wstring(port);

  WNDCLASSW wc = {0};
  wc.lpfnWndProc = WndProc;
  wc.hInstance = hInstance;
  wc.lpszClassName = L"FishDesktopAppWindow";
  RegisterClassW(&wc);

  DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
  if (FISH_APP_RESIZABLE) {
    style |= WS_THICKFRAME | WS_MAXIMIZEBOX;
  }

  HWND hwnd = CreateWindowExW(
      0, wc.lpszClassName, FISH_APP_TITLE, style,
      CW_USEDEFAULT, CW_USEDEFAULT, FISH_APP_WIDTH, FISH_APP_HEIGHT,
      NULL, NULL, hInstance, NULL);
  if (!hwnd) {
    stop_child_server();
    return 1;
  }
  ShowWindow(hwnd, nCmdShow);

  std::wstring start_url = g_allowed_origin + L"/";
  CreateCoreWebView2EnvironmentWithOptions(
      nullptr, nullptr, nullptr,
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [hwnd, start_url, token](HRESULT result, ICoreWebView2Environment *env) -> HRESULT {
            if (FAILED(result) || env == nullptr) return result;
            env->CreateCoreWebView2Controller(
                hwnd,
                Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [hwnd, start_url, token](HRESULT r2, ICoreWebView2Controller *ctrl) -> HRESULT {
                      if (FAILED(r2) || ctrl == nullptr) return r2;
                      g_controller = ctrl;
                      RECT bounds;
                      GetClientRect(hwnd, &bounds);
                      g_controller->put_Bounds(bounds);

                      ComPtr<ICoreWebView2> webview;
                      g_controller->get_CoreWebView2(&webview);
                      std::wstring filter_uri = g_allowed_origin + L"/*";
                      webview->AddWebResourceRequestedFilter(
                          filter_uri.c_str(), COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);

                      EventRegistrationToken resToken;
                      webview->add_WebResourceRequested(
                          Callback<ICoreWebView2WebResourceRequestedEventHandler>(
                              [token](ICoreWebView2 *, ICoreWebView2WebResourceRequestedEventArgs *args) -> HRESULT {
                                ComPtr<ICoreWebView2WebResourceRequest> req;
                                if (SUCCEEDED(args->get_Request(&req)) && req != nullptr) {
                                  LPWSTR uri = nullptr;
                                  req->get_Uri(&uri);
                                  if (is_allowed_loopback_uri(uri)) {
                                    ComPtr<ICoreWebView2HttpRequestHeaders> headers;
                                    if (SUCCEEDED(req->get_Headers(&headers)) && headers != nullptr) {
                                      headers->SetHeader(L"X-Fish-App-Token", token.c_str());
                                    }
                                  }
                                  if (uri != nullptr) CoTaskMemFree(uri);
                                }
                                return S_OK;
                              }).Get(),
                          &resToken);

                      EventRegistrationToken navToken;
                      webview->add_NavigationStarting(
                          Callback<ICoreWebView2NavigationStartingEventHandler>(
                              [](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *args) -> HRESULT {
                                LPWSTR uri = nullptr;
                                args->get_Uri(&uri);
                                if (!is_allowed_loopback_uri(uri)) {
                                  args->put_Cancel(TRUE);
                                }
                                if (uri != nullptr) CoTaskMemFree(uri);
                                return S_OK;
                              }).Get(),
                          &navToken);

                      EventRegistrationToken newWinToken;
                      webview->add_NewWindowRequested(
                          Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                              [](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *args) -> HRESULT {
                                LPWSTR uri = nullptr;
                                args->get_Uri(&uri);
                                if (!is_allowed_loopback_uri(uri)) {
                                  args->put_Handled(TRUE);
                                }
                                if (uri != nullptr) CoTaskMemFree(uri);
                                return S_OK;
                              }).Get(),
                          &newWinToken);

                      EventRegistrationToken msgToken;
                      webview->add_WebMessageReceived(
                          Callback<ICoreWebView2WebMessageReceivedEventHandler>(
                              [](ICoreWebView2 *, ICoreWebView2WebMessageReceivedEventArgs *args) -> HRESULT {
                                LPWSTR src = nullptr;
                                args->get_Source(&src);
                                bool ok = is_allowed_loopback_uri(src);
                                if (src != nullptr) CoTaskMemFree(src);
                                (void)ok;
                                return S_OK;
                              }).Get(),
                          &msgToken);

                      webview->Navigate(start_url.c_str());
                      return S_OK;
                    }).Get());
            return S_OK;
          }).Get());

  MSG msg;
  while (GetMessageW(&msg, NULL, 0, 0)) {
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }
  stop_child_server();
  CoUninitialize();
  return 0;
}
`;
}

// Generates all platform desktop bundle artifacts for `spec`.
export function desktopBundleOf(spec: Ref<DesktopAppSpec>): DesktopBundle {
  return {
    spec: spec.clone(),
    infoPlist: infoPlistOf(spec),
    macosHostM: macosHostOf(spec),
    linuxHostC: linuxHostOf(spec),
    linuxDesktopEntry: linuxDesktopEntryOf(spec),
    windowsHostCpp: windowsHostOf(spec),
  };
}
