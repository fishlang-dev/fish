// mkdtempSync: a new directory named by the prefix and six random characters.
int32_t fsh_rt_fs_mkdtemp(fsh_str *prefix, fsh_str **out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(prefix);
  if (!c) return fsh_fs_failed(error, EINVAL, "mkdtemp", "");
  if (FSH_VIRTUAL) {
    char *made = NULL;
    int err = fsh_sim_fs_mkdtemp_c(c, &made);
    int32_t result = 1;
    if (err == 0) {
      *out = fsh_rt_str_from_cstring(made);
      free(made);
    } else {
      result = fsh_fs_failed(error, err, "mkdtemp", c);
    }
    fsh_rt_free(c);
    return result;
  }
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
    int made = FSH_VIRTUAL ? fsh_sim_fs_mkdir_one(at, (uint32_t)mode) : (mkdir(at, (mode_t)mode) == 0 ? 0 : errno);
    char *slash = strrchr(at, '/');
    if (!recursive) failure = made;
    else if (made == 0) {
      if (!*out) *out = fsh_rt_str_from_cstring(at);
    } else if (made == EACCES || made == EIO || made == ENOSPC || made == ENOTDIR || made == EPERM) failure = made;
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
      if (FSH_VIRTUAL) {
        int64_t so[8];
        double st_t[4];
        int64_t sr = fsh_sim_fs_path_stat(at, 1, so, st_t);
        if (sr < 0) failure = (int)(-sr);
        else if (so[2] != FSH_SIM_INODE_DIR) failure = made == EEXIST && count > 0 ? ENOTDIR : EEXIST;
      } else {
        struct stat st;
        if (stat(at, &st) != 0) failure = errno;
        else if (!S_ISDIR(st.st_mode)) failure = made == EEXIST && count > 0 ? ENOTDIR : EEXIST;
      }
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
  int32_t result;
  if (!a || !b) {
    result = fsh_fs_failed_two(error, EINVAL, "rename", a ? a : "", b ? b : "");
  } else if (FSH_VIRTUAL) {
    int err = fsh_sim_fs_rename_c(a, b);
    result = err ? fsh_fs_failed_two(error, err, "rename", a, b) : 1;
  } else {
    result = rename(a, b) != 0 ? fsh_fs_failed_two(error, errno, "rename", a, b) : 1;
  }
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
  int created = 0;
  int out = open(to, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, src.st_mode);
  if (out >= 0) {
    created = 1;
  } else if (!(mode & 1) && errno == EEXIST) {
    out = open(to, O_WRONLY | O_CREAT | O_CLOEXEC, src.st_mode);
  }
  if (out < 0) {
    int failure = errno;
    close(in);
    return failure;
  }
  int failure = 0;
  if (!created) {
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
  if (failure && created) unlink(to);
  return failure;
}

// copyFileSync, its mode the bits of COPYFILE_EXCL (1), COPYFILE_FICLONE (2) and
// COPYFILE_FICLONE_FORCE (4), checked before the copy.
int32_t fsh_rt_fs_copyfile(fsh_str *from, fsh_str *to, int64_t mode, fsh_str **error) {
  if (mode < 0 || mode > 7) return fsh_io_parts(error, "mode is out of range: >= 0 && <= 7", "ERR_OUT_OF_RANGE", "", NULL);
  char *a = fsh_rt_str_cstring(from), *b = fsh_rt_str_cstring(to);
  int failure = !a || !b ? EINVAL : FSH_VIRTUAL ? fsh_sim_fs_copy_file_c(a, b, mode) : fsh_copy_file(a, b, mode);
  int32_t result = failure ? fsh_fs_failed_two(error, failure, "copyfile", a ? a : "", b ? b : "") : 1;
  fsh_rt_free(a);
  fsh_rt_free(b);
  return result;
}

// unlinkSync.
int32_t fsh_rt_fs_unlink(fsh_str *path, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "unlink", "");
  int32_t result;
  if (FSH_VIRTUAL) {
    int err = fsh_sim_fs_unlink_c(c);
    result = err == 0 ? 1 : fsh_fs_failed(error, err, "unlink", c);
  } else {
    result = unlink(c) == 0 ? 1 : fsh_fs_failed(error, errno, "unlink", c);
  }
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
  if (FSH_VIRTUAL) return fsh_sim_fs_open(path, flags, mode);
  int fd;
  do fd = open(path, (int)flags | O_CLOEXEC, (int)mode);
  while (fd < 0 && errno == EINTR);
  return fd < 0 ? -errno : fd;
}

// readSync and writeSync: the count moved, or -errno; a position below 0 is the file's own.
int64_t fsh_rt_fd_read(int64_t fd, uint8_t *at, int64_t length, int64_t position) {
  if (FSH_VIRTUAL && (fd < 0 || fd >= FSH_SIM_FD_BASE)) return fsh_sim_fs_read(fd, at, length, position);
  ssize_t n;
  do n = position < 0 ? read((int)fd, at, (size_t)length) : pread((int)fd, at, (size_t)length, (off_t)position);
  while (n < 0 && errno == EINTR);
  return n < 0 ? -errno : n;
}

// A file's bytes from position put on the end of a byte array, count of them, or fewer when the file
// ends or a read fails first.
void fsh_rt_fd_append(int64_t fd, int64_t position, int64_t count, fsh_array *a) {
  if (count <= 0) return;
  fsh_array_room(a, count, 1);
  while (count > 0) {
    int64_t n = fsh_rt_fd_read(fd, (uint8_t *)a->data + a->length, count, position);
    if (n <= 0) return;
    a->length += n;
    position += n;
    count -= n;
  }
}

int64_t fsh_rt_fd_write(int64_t fd, const uint8_t *at, int64_t length, int64_t position) {
  if (FSH_VIRTUAL && (fd < 0 || fd >= FSH_SIM_FD_BASE)) return fsh_sim_fs_write(fd, at, length, position);
  ssize_t n;
  do n = position < 0 ? write((int)fd, at, (size_t)length) : pwrite((int)fd, at, (size_t)length, (off_t)position);
  while (n < 0 && errno == EINTR);
  return n < 0 ? -errno : n;
}

static double fsh_stat_ms(struct timespec t) {
  return (double)t.tv_sec * 1000 + (double)t.tv_nsec / 1e6;
}

// Whether a descriptor's file keeps a position a read can leave where it was, as a pipe doesn't.
int32_t fsh_rt_fd_seekable(int64_t fd) {
  if (FSH_VIRTUAL && (fd < 0 || fd >= FSH_SIM_FD_BASE)) return fsh_sim_fs_fd_seekable(fd);
  struct stat st;
  return fstat((int)fd, &st) == 0 && (S_ISREG(st.st_mode) || S_ISBLK(st.st_mode));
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
  if (FSH_VIRTUAL && (fd < 0 || fd >= FSH_SIM_FD_BASE)) return fsh_sim_fs_fd_stat(fd, out, times);
  struct stat st;
  if (fstat((int)fd, &st) != 0) return -errno;
  fsh_stat_fill(&st, out, times);
  return 0;
}

// statSync and lstatSync: 0 with what Stats holds, or -errno.
int64_t fsh_rt_path_stat(const char *path, int64_t follow, int64_t *out, double *times) {
  if (FSH_VIRTUAL) return fsh_sim_fs_path_stat(path, follow, out, times);
  struct stat st;
  if ((follow ? stat(path, &st) : lstat(path, &st)) != 0) return -errno;
  fsh_stat_fill(&st, out, times);
  return 0;
}

// A regular file opened to be sent, and what Stats holds of it: its descriptor, -2 when the process
// or the system has none left, or -1 for anything else. O_NONBLOCK keeps a FIFO put there from
// holding the open; it also refuses a file another process holds a lease on, which is waited for.
int64_t fsh_rt_fd_open_file(const char *path, int64_t *out, double *times) {
#ifdef _WIN32
  int64_t fd = fsh_rt_fd_open(path, O_RDONLY, 0);
#else
  int64_t fd = fsh_rt_fd_open(path, O_RDONLY | O_NONBLOCK, 0);
  if (fd == -EWOULDBLOCK && fsh_rt_path_stat(path, 1, out, times) == 0 && out[2] == 1) fd = fsh_rt_fd_open(path, O_RDONLY, 0);
#endif
  if (fd < 0) return fd == -EMFILE || fd == -ENFILE ? -2 : -1;
  if (fsh_rt_fd_stat(fd, out, times) == 0 && out[2] == 1) return fd;
  if (FSH_VIRTUAL && fd >= FSH_SIM_FD_BASE) fsh_sim_fs_fd_call(3, fd, 0);
  else close((int)fd);
  return -1;
}

static int fsh_static_segment_ok(const char *seg, size_t len) {
  if (len == 0) return 0;
  if (len == 1 && seg[0] == '.') return 0;
  if (len == 2 && seg[0] == '.' && seg[1] == '.') return 0;
  for (size_t i = 0; i < len; i++) {
    if (seg[i] == '/' || seg[i] == '\\' || seg[i] == '\0') return 0;
  }
  return 1;
}

#ifndef _WIN32
static int fsh_static_open_leaf(int dirfd, const char *name, struct stat *st, int *err_out) {
  int fd;
  do fd = openat(dirfd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
  while (fd < 0 && errno == EINTR);
  if (fd < 0 && errno == EWOULDBLOCK) {
    struct stat lst;
    if (fstatat(dirfd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 && S_ISREG(lst.st_mode)) {
      do fd = openat(dirfd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
      while (fd < 0 && errno == EINTR);
    }
  }
  if (fd < 0) {
    *err_out = errno;
    return -1;
  }
  if (fstat(fd, st) != 0) {
    *err_out = errno;
    close(fd);
    return -1;
  }
  *err_out = 0;
  return fd;
}

// Move fd onto the lowest free descriptor after closing dirfd so opening through a directory fd
// does not leave a hole below the returned descriptor.
static int fsh_static_collapse(int dirfd, int fd) {
  close(dirfd);
  int low = fcntl(fd, F_DUPFD_CLOEXEC, 0);
  if (low >= 0) {
    if (low < fd) {
      close(fd);
      return low;
    }
    close(low);
  }
  return fd;
}
#endif

// A regular file below root opened segment by segment with O_NOFOLLOW so symlinks inside root
// cannot escape it between check and open. Fills out and times as fsh_rt_fd_stat does, sets
// *used_index to 1 when index was opened inside a directory, and returns the open descriptor,
// -2 when no descriptors are left, or -1 otherwise.
int64_t fsh_rt_fd_open_static(
  const char *root,
  const char *rel,
  const char *index,
  int64_t *out,
  double *times,
  int32_t *used_index
) {
  if (!root || !root[0] || !rel || !out || !times) return -1;
  if (used_index) *used_index = 0;
  size_t p_len = strlen(rel);
  if (p_len > 0 && rel[0] == '/') return -1;
  int want_dir = (p_len == 0 || rel[p_len - 1] == '/');
  size_t walk_len = (want_dir && p_len > 0) ? p_len - 1 : p_len;
  size_t ilen = index ? strlen(index) : 0;
  if (ilen > 0 && !fsh_static_segment_ok(index, ilen)) return -1;
  if (walk_len > 0) {
    const char *p = rel;
    const char *end = rel + walk_len;
    while (p < end) {
      const char *slash = memchr(p, '/', (size_t)(end - p));
      const char *seg_end = slash ? slash : end;
      if (!fsh_static_segment_ok(p, (size_t)(seg_end - p))) return -1;
      if (!slash) break;
      p = slash + 1;
      if (p == end) return -1;
    }
  }
  if (FSH_VIRTUAL) {
    fsh_sim_fs_ensure();
    fsh_sim_inode *cur = NULL;
    if (fsh_sim_fs_resolve(root, 1, 0, &cur, NULL, NULL, NULL) < 0 || !cur || cur->kind != FSH_SIM_INODE_DIR) return -1;
    if (walk_len > 0) {
      const char *p = rel;
      const char *end = rel + walk_len;
      while (p < end) {
        const char *slash = memchr(p, '/', (size_t)(end - p));
        const char *seg_end = slash ? slash : end;
        int64_t idx = fsh_sim_dir_find_idx(cur, p, (size_t)(seg_end - p));
        if (idx < 0) return -1;
        fsh_sim_inode *child = cur->entries[idx].node;
        if (child->kind == FSH_SIM_INODE_LINK) return -1;
        int is_last = (slash == NULL);
        if (!is_last || want_dir) {
          if (child->kind != FSH_SIM_INODE_DIR) return -1;
          cur = child;
        } else {
          if (child->kind == FSH_SIM_INODE_FILE) {
            fsh_sim_stat_fill(child, out, times);
            return fsh_sim_fd_alloc(child, O_RDONLY);
          }
          if (child->kind == FSH_SIM_INODE_DIR) {
            cur = child;
            break;
          }
          return -1;
        }
        if (is_last) break;
        p = slash + 1;
      }
    }
    if (ilen == 0) return -1;
    int64_t idx = fsh_sim_dir_find_idx(cur, index, ilen);
    if (idx < 0) return -1;
    fsh_sim_inode *leaf = cur->entries[idx].node;
    if (leaf->kind != FSH_SIM_INODE_FILE) return -1;
    fsh_sim_stat_fill(leaf, out, times);
    if (used_index) *used_index = 1;
    return fsh_sim_fd_alloc(leaf, O_RDONLY);
  }
#ifdef _WIN32
  size_t rlen = strlen(root);
  int has_slash = (rlen > 0 && (root[rlen - 1] == '/' || root[rlen - 1] == '\\'));
  size_t cap = rlen + 1 + walk_len + 1 + ilen + 1;
  char *buf = fsh_rt_alloc(cap);
  size_t pos = 0;
  memcpy(buf + pos, root, rlen); pos += rlen;
  if (walk_len > 0) {
    if (!has_slash) buf[pos++] = '/';
    memcpy(buf + pos, rel, walk_len); pos += walk_len;
    has_slash = 0;
  }
  buf[pos] = '\0';
  int64_t fd = -1;
  if (!want_dir) {
    fd = fsh_rt_fd_open_file(buf, out, times);
    if (fd >= 0 || fd == -2) {
      fsh_rt_free(buf);
      return fd;
    }
  }
  struct stat st;
  if (ilen > 0 && stat(buf, &st) == 0 && S_ISDIR(st.st_mode)) {
    if (!has_slash) buf[pos++] = '/';
    memcpy(buf + pos, index, ilen); pos += ilen;
    buf[pos] = '\0';
    fd = fsh_rt_fd_open_file(buf, out, times);
    if (fd >= 0 && used_index) *used_index = 1;
  }
  fsh_rt_free(buf);
  return fd;
#else
  int dirfd;
  do dirfd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  while (dirfd < 0 && errno == EINTR);
  if (dirfd < 0) {
    int err = errno;
    if (err == EMFILE || err == ENFILE) {
      if (root[0] == '/') {
        size_t rlen = strlen(root);
        size_t cap = rlen + 1 + walk_len + 1;
        char *probe = fsh_rt_alloc(cap);
        size_t pos = 0;
        memcpy(probe, root, rlen); pos += rlen;
        if (walk_len > 0) {
          if (rlen == 0 || root[rlen - 1] != '/') probe[pos++] = '/';
          memcpy(probe + pos, rel, walk_len); pos += walk_len;
        }
        probe[pos] = '\0';
        struct stat pst;
        int missing = (lstat(probe, &pst) != 0 && (errno == ENOENT || errno == ENOTDIR));
        fsh_rt_free(probe);
        if (missing) return -1;
      }
      return -2;
    }
    return -1;
  }
  struct stat st;
  if (walk_len > 0) {
    const char *p = rel;
    const char *end = rel + walk_len;
    while (p < end) {
      const char *slash = memchr(p, '/', (size_t)(end - p));
      const char *seg_end = slash ? slash : end;
      size_t seg_len = (size_t)(seg_end - p);
      int is_last = (slash == NULL);
      char seg_stack[256];
      char *seg = seg_len < sizeof seg_stack ? seg_stack : fsh_rt_alloc(seg_len + 1);
      memcpy(seg, p, seg_len);
      seg[seg_len] = '\0';
      if (!is_last || want_dir) {
        int next;
        do next = openat(dirfd, seg, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        while (next < 0 && errno == EINTR);
        int err = errno;
        if (seg != seg_stack) fsh_rt_free(seg);
        if (next < 0) {
          close(dirfd);
          return err == EMFILE || err == ENFILE ? -2 : -1;
        }
        dirfd = fsh_static_collapse(dirfd, next);
      } else {
        int err = 0;
        int fd = fsh_static_open_leaf(dirfd, seg, &st, &err);
        if (seg != seg_stack) fsh_rt_free(seg);
        if (fd < 0) {
          close(dirfd);
          return err == EMFILE || err == ENFILE ? -2 : -1;
        }
        fd = fsh_static_collapse(dirfd, fd);
        if (S_ISREG(st.st_mode)) {
          fsh_stat_fill(&st, out, times);
          return fd;
        }
        if (S_ISDIR(st.st_mode)) {
          dirfd = fd;
          break;
        }
        close(fd);
        return -1;
      }
      if (is_last) break;
      p = slash + 1;
    }
  }
  if (ilen == 0) {
    close(dirfd);
    return -1;
  }
  int err = 0;
  int fd = fsh_static_open_leaf(dirfd, index, &st, &err);
  if (fd < 0) {
    close(dirfd);
    return err == EMFILE || err == ENFILE ? -2 : -1;
  }
  fd = fsh_static_collapse(dirfd, fd);
  if (!S_ISREG(st.st_mode)) {
    close(fd);
    return -1;
  }
  fsh_stat_fill(&st, out, times);
  if (used_index) *used_index = 1;
  return fd;
#endif
}

#if !defined(_WIN32) && !defined(__wasi__)
#include <sys/resource.h>
#endif

// Whether a descriptor is in the lower half of those the process may have. The lowest one free is
// always given, so keeping only these open leaves the upper half to connections.
int64_t fsh_rt_fd_low(int64_t fd) {
#if !defined(_WIN32) && !defined(__wasi__)
  struct rlimit l;
  if (getrlimit(RLIMIT_NOFILE, &l) == 0) return (rlim_t)fd < l.rlim_cur / 2;
#endif
  return fd < 128;
}

// fs.constants' open flags, by their place in the list std's constants reads them in.
int64_t fsh_rt_fd_open_flag(int64_t which) {
  static const int64_t flags[] = {O_RDONLY, O_WRONLY, O_RDWR, O_CREAT, O_EXCL, O_TRUNC, O_APPEND, O_NOFOLLOW, O_SYNC};
  return which >= 0 && which < (int64_t)(sizeof flags / sizeof flags[0]) ? flags[which] : 0;
}

// macOS's fsync leaves the data in the drive's cache, where power loss can still take it;
// F_FULLFSYNC flushes the drive too. A file system that refuses it gets fsync, as SQLite and
// libuv (so Node) do.
#ifdef __APPLE__
static int fsh_full_fsync(int fd) {
  if (fcntl(fd, F_FULLFSYNC) == 0) return 0;
  return fsync(fd);
}
#endif

// ftruncateSync, fchmodSync, fsyncSync, closeSync and fdatasyncSync on a bare descriptor, by
// which: 0, or -errno. macOS and Windows have no fdatasync, so it syncs the whole file there, as
// fsyncSync does.
// close's EINTR has still closed it, as libuv takes it. Which 5 is lockFileSync's flock, value
// 1 for shared, 2 for exclusive and 3 to unlock, plus 4 not to wait; Windows and WASI have none.
int64_t fsh_rt_fd_call(int64_t which, int64_t fd, int64_t value) {
  if (FSH_VIRTUAL && (fd < 0 || fd >= FSH_SIM_FD_BASE)) return fsh_sim_fs_fd_call(which, fd, value);
  int r;
  switch (which) {
    case 0: do r = ftruncate((int)fd, (off_t)value); while (r < 0 && errno == EINTR); break;
    case 1: do r = fchmod((int)fd, (mode_t)value); while (r < 0 && errno == EINTR); break;
#ifdef __APPLE__
    case 2: case 4: r = fsh_full_fsync((int)fd); break;
#else
    case 2: r = fsync((int)fd); break;
    case 4: r = fdatasync((int)fd); break;
#endif
#if defined(_WIN32) || defined(__wasi__)
    case 5: errno = ENOSYS; r = -1; break;
#else
    case 5: {
      int op = ((value & 3) == 1 ? LOCK_SH : (value & 3) == 2 ? LOCK_EX : LOCK_UN) | (value & 4 ? LOCK_NB : 0);
      do r = flock((int)fd, op); while (r < 0 && errno == EINTR);
      break;
    }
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
#if defined(_WIN32)
int64_t fsh_rt_mmap_map(int64_t fd, int64_t length) {
  if (fd < 0) {
    if (length <= 0) return -EINVAL;
    void *at = VirtualAlloc(NULL, (size_t)length, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    return at ? (int64_t)(uintptr_t)at : -ENOMEM;
  }
  return FSH_VIRTUAL ? -ENOTSUP : -ENOSYS;
}
void fsh_rt_mmap_unmap(int64_t at, int64_t length) {
  (void)length;
  if (at > 0) VirtualFree((void *)(uintptr_t)at, 0, MEM_RELEASE);
}
#elif defined(__wasi__)
int64_t fsh_rt_mmap_map(int64_t fd, int64_t length) { return FSH_VIRTUAL ? -ENOTSUP : -ENOSYS; }
void fsh_rt_mmap_unmap(int64_t at, int64_t length) {}
#else
#include <sys/mman.h>
#ifndef MAP_ANON
#define MAP_ANON MAP_ANONYMOUS
#endif
#define FSH_MAPS 256
static uintptr_t fsh_maps[FSH_MAPS][2];
static int64_t fsh_maps_count = 0;
static struct sigaction fsh_maps_bus, fsh_maps_segv;
static pthread_once_t fsh_maps_once = PTHREAD_ONCE_INIT;

// Runs on the faulting thread in a signal frame, which a panic's unwind can't cross, so it does
// what a panic leaves visible and exits.
static void fsh_maps_fault(int sig, siginfo_t *info, void *context) {
  (void)context;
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

// The mapping's address, or -errno. When `fd < 0`, allocates an anonymous read-write private
// mapping directly from the OS (used by the Fish allocator); otherwise maps the file read-only
// and shared. A file mapping past the table's room still works; a truncation under it crashes
// with SIGBUS rather than panicking.
int64_t fsh_rt_mmap_map(int64_t fd, int64_t length) {
  if (fd < 0) {
    if (length <= 0) return -EINVAL;
    void *at = mmap(NULL, (size_t)length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    return at == MAP_FAILED ? -errno : (int64_t)(uintptr_t)at;
  }
  if (FSH_VIRTUAL) return -ENOTSUP;
  pthread_once(&fsh_maps_once, fsh_maps_start);
  void *at = mmap(NULL, (size_t)length, PROT_READ, MAP_SHARED, (int)fd, 0);
  if (at == MAP_FAILED) return -errno;
  for (int i = 0; i < FSH_MAPS; i++) {
    uintptr_t free_slot = 0;
    if (__atomic_load_n(&fsh_maps[i][0], __ATOMIC_ACQUIRE) != 0) continue;
    if (!__atomic_compare_exchange_n(&fsh_maps[i][0], &free_slot, (uintptr_t)at, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) continue;
    __atomic_store_n(&fsh_maps[i][1], (uintptr_t)at + (uintptr_t)length, __ATOMIC_RELEASE);
    __atomic_fetch_add(&fsh_maps_count, 1, __ATOMIC_RELEASE);
    break;
  }
  return (int64_t)(uintptr_t)at;
}

void fsh_rt_mmap_unmap(int64_t at, int64_t length) {
  if (__atomic_load_n(&fsh_maps_count, __ATOMIC_ACQUIRE) > 0) {
    for (int i = 0; i < FSH_MAPS; i++) {
      if (__atomic_load_n(&fsh_maps[i][0], __ATOMIC_ACQUIRE) != (uintptr_t)at) continue;
      __atomic_store_n(&fsh_maps[i][1], 0, __ATOMIC_RELEASE);
      __atomic_store_n(&fsh_maps[i][0], 0, __ATOMIC_RELEASE);
      __atomic_fetch_sub(&fsh_maps_count, 1, __ATOMIC_RELEASE);
      break;
    }
  }
  munmap((void *)(uintptr_t)at, (size_t)length);
}
#endif

// A FileHandle's descriptor: counted, and closed when the last count goes unless close took it
// first, so a handle dropped without close still closes its file. A call on the blocking pool
// holds the descriptor in flight from just before its system call until just after, so a close
// from another task can't free the number for reuse under it: the close then falls to the last
// call to finish.
typedef struct fsh_fd {
  int64_t count;
  int64_t fd;
  int64_t busy;
  int32_t closing;
  pthread_mutex_t lock;
} fsh_fd;

fsh_fd *fsh_rt_fd_hold(int64_t fd) {
  fsh_fd *f = fsh_rt_alloc(sizeof *f);
  f->count = 1;
  f->fd = fd;
  f->busy = 0;
  f->closing = 0;
  pthread_mutex_init(&f->lock, NULL);
  return f;
}

// The file's own position, moved by `by` when it is still at from, or from is below 0; -2 when it
// is elsewhere, and -1 for a file closed or with no position.
int64_t fsh_rt_fd_move(fsh_fd **f, int64_t by, int64_t from) {
  pthread_mutex_lock(&(*f)->lock);
  int64_t raw = (*f)->fd;
  if (FSH_VIRTUAL && (raw < 0 || raw >= FSH_SIM_FD_BASE)) {
    int64_t at = fsh_sim_fs_fd_move(raw, by, from);
    pthread_mutex_unlock(&(*f)->lock);
    return at;
  }
  int fd = (int)raw;
  off_t at = fd < 0 ? -1 : lseek(fd, 0, SEEK_CUR);
  if (at >= 0 && from >= 0 && at != (off_t)from) at = -2;
  else if (at >= 0 && by != 0) at = lseek(fd, (off_t)by, SEEK_CUR);
  pthread_mutex_unlock(&(*f)->lock);
  return at;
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
  char *s = fsh_xmalloc(n + m + 2);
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
    w->entries = fsh_xrealloc(w->entries, (size_t)w->entry_room * sizeof *w->entries);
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
      found = fsh_xrealloc(found, (size_t)room * sizeof *found);
    }
    found[*count].name = strdup(de->d_name);
    found[*count].ino = de->d_ino;
    (*count)++;
  }
  closedir(d);
  if (!*count) return;
  qsort(found, (size_t)*count, sizeof *found, fsh_watch_name_order);
  *names = fsh_xmalloc((size_t)*count * sizeof **names);
  *inos = fsh_xmalloc((size_t)*count * sizeof **inos);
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
    w->by_wd = fsh_xrealloc(w->by_wd, (size_t)room * sizeof *w->by_wd);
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
  if (FSH_VIRTUAL) return -ENOTSUP;
  struct stat st;
  if (stat(path, &st) != 0) return -errno;
  fsh_watch *w = fsh_xcalloc(1, sizeof *w);
  w->refs = 1;
  w->queue = -1;
  w->recursive = (int)recursive;
  w->single = !S_ISDIR(st.st_mode);
  w->root = strdup(path);
  const char *slash = strrchr(path, '/');
  w->base = strdup(slash && slash[1] ? slash + 1 : path);
  if (fsh_pipe_cloexec(w->wake) != 0) {
    int failed = errno;
    free(w->root);
    free(w->base);
    free(w);
    return -failed;
  }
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
  int32_t result;
  if (FSH_VIRTUAL) {
    int err = fsh_sim_fs_access_c(c, mode);
    result = err == 0 ? 1 : fsh_fs_failed(error, err, "access", c);
  } else {
    result = access(c, (int)mode) == 0 ? 1 : fsh_fs_failed(error, errno, "access", c);
  }
  fsh_rt_free(c);
  return result;
}

// chmodSync, its mode already checked by std.
int32_t fsh_rt_fs_chmod(fsh_str *path, int64_t mode, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "chmod", "");
  int32_t result;
  if (FSH_VIRTUAL) {
    int err = fsh_sim_fs_chmod_c(c, mode);
    result = err == 0 ? 1 : fsh_fs_failed(error, err, "chmod", c);
  } else {
    result = chmod(c, (mode_t)mode) == 0 ? 1 : fsh_fs_failed(error, errno, "chmod", c);
  }
  fsh_rt_free(c);
  return result;
}

// symlinkSync, or with symbolic 0 linkSync: path made a link to target.
int32_t fsh_rt_fs_link(fsh_str *target, fsh_str *path, int32_t symbolic, fsh_str **error) {
  const char *syscall = symbolic ? "symlink" : "link";
  char *a = fsh_rt_str_cstring(target), *b = fsh_rt_str_cstring(path);
  int32_t result;
  if (!a || !b) {
    result = fsh_fs_failed_two(error, EINVAL, syscall, a ? a : "", b ? b : "");
  } else if (FSH_VIRTUAL) {
    int err = symbolic ? fsh_sim_fs_symlink_c(a, b) : fsh_sim_fs_link_c(a, b);
    result = err != 0 ? fsh_fs_failed_two(error, err, syscall, a, b) : 1;
  } else {
    result = (symbolic ? symlink(a, b) : link(a, b)) != 0 ? fsh_fs_failed_two(error, errno, syscall, a, b) : 1;
  }
  fsh_rt_free(a);
  fsh_rt_free(b);
  return result;
}

// readlinkSync: a link's text, read into a buffer grown until it holds all of it.
int32_t fsh_rt_fs_readlink(fsh_str *path, fsh_str **out, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "readlink", "");
  if (FSH_VIRTUAL) {
    char *target = NULL;
    int err = fsh_sim_fs_readlink_c(c, &target);
    int32_t result = 1;
    if (err == 0) {
      *out = fsh_rt_str_from_cstring(target);
      free(target);
    } else {
      result = fsh_fs_failed(error, err, "readlink", c);
    }
    fsh_rt_free(c);
    return result;
  }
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
  if (FSH_VIRTUAL) {
    char *resolved = NULL;
    int r = fsh_sim_fs_realpath_c(c, &resolved);
    if (r < 0) {
      int32_t failed = fsh_fs_failed(error, -r, "realpath", c);
      fsh_rt_free(c);
      return failed;
    }
    fsh_rt_free(c);
    *out = fsh_rt_str_from_cstring(resolved);
    free(resolved);
    return 1;
  }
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
  if (FSH_VIRTUAL) {
    int err = fsh_sim_fs_utimes_c(c, atime, mtime, follow);
    int32_t result = err == 0 ? 1 : fsh_fs_failed(error, err, syscall, c);
    fsh_rt_free(c);
    return result;
  }
  struct timespec ts[2] = {fsh_utime_spec(atime), fsh_utime_spec(mtime)};
  int32_t result = utimensat(AT_FDCWD, c, ts, follow ? 0 : AT_SYMLINK_NOFOLLOW) == 0 ? 1 : fsh_fs_failed(error, errno, syscall, c);
  fsh_rt_free(c);
  return result;
}

#ifdef _WIN32
// An entry another process removed since the walk listed it is gone already, which is no failure.
static int fsh_remove_one(const char *path, const struct stat *st, int kind, struct FTW *walk) {
  (void)st;
  (void)kind;
  (void)walk;
  return remove(path) != 0 && errno != ENOENT;
}

static int fsh_remove_tree(const char *path, int link) {
  (void)link;
  return nftw(path, fsh_remove_one, 16, FTW_DEPTH | FTW_PHYS);
}
#else
// Each entry is removed through the directory it was listed in, held open, and a directory entered
// only when it isn't a link. A path would be resolved again at each step, so a folder swapped for a
// link part way would have the link's target emptied in its place.
struct fsh_doomed { DIR *dir; dev_t dev; ino_t ino; char *names; size_t at, size; };

// The innermost directories kept open. One above them is closed, and opened again as the ".." of
// the one inside it, only if it is the same directory.
#ifdef __wasi__
#define FSH_DOOMED_OPEN SIZE_MAX // a preopened directory's ".." can't be opened
#else
#define FSH_DOOMED_OPEN 16
#endif

// Opens for looking entries up alone, which needs no permission to list the directory.
#if defined(O_PATH)
#define FSH_O_LOOKUP O_PATH
#elif defined(O_SEARCH)
#define FSH_O_LOOKUP O_SEARCH
#else
#define FSH_O_LOOKUP O_RDONLY
#endif

// An entry another process removed since it was listed is gone already, which is no failure. One it
// swapped for a link or a file is removed itself.
static int fsh_remove_at(int dir, const char *name, int flags) {
  if (dir == -1) return -1; // dirfd failed, and set errno
  if (unlinkat(dir, name, flags) == 0 || errno == ENOENT) return 0;
  return flags != 0 && errno == ENOTDIR ? fsh_remove_at(dir, name, 0) : -1;
}

static int fsh_doomed_open(struct fsh_doomed *f, int dir, const char *name, int flags) {
  struct stat st;
  if (dir == -1) return -1;
  int fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | flags);
  if (fd < 0) return -1;
  if (fstat(fd, &st) != 0 || !(f->dir = fdopendir(fd))) {
    int failed = errno;
    close(fd);
    errno = failed;
    return -1;
  }
  f->dev = st.st_dev;
  f->ino = st.st_ino;
  return 0;
}

static void fsh_doomed_free(struct fsh_doomed *f) {
  int failed = errno;
  if (f->dir) closedir(f->dir);
  free(f->names);
  errno = failed;
}

// Opens a directory and lists it whole, since removing entries while reading them can skip some.
static int fsh_doomed_enter(struct fsh_doomed *f, int dir, const char *name) {
  memset(f, 0, sizeof *f);
  if (fsh_doomed_open(f, dir, name, O_NOFOLLOW) != 0) return -1;
  size_t room = 0;
  for (;;) {
    errno = 0;
    struct dirent *e = readdir(f->dir);
    if (!e) {
      if (errno == 0) return 0;
      break;
    }
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
    size_t n = strlen(e->d_name) + 1;
    if (f->size + n > room) {
      room = room * 2 + n + 256;
      char *more = realloc(f->names, room);
      if (!more) break;
      f->names = more;
    }
    memcpy(f->names + f->size, e->d_name, n);
    f->size += n;
  }
  fsh_doomed_free(f);
  return -1;
}

// Opens the directory above the innermost again, from the top and through no link, where ".." didn't
// lead there. Gives how many levels are left: fewer when another process removed one of them, which
// takes all inside it, and none for the whole tree. One that isn't the directory left there is
// refused, giving -1.
static ptrdiff_t fsh_doomed_again(struct fsh_doomed *stack, size_t depth, int top, const char *name) {
  for (size_t i = 0; i + 1 < depth; i++) {
    struct fsh_doomed again = { 0 };
    struct fsh_doomed *above = i > 0 ? &stack[i - 1] : NULL;
    if (fsh_doomed_open(&again, above ? dirfd(above->dir) : top, above ? above->names + above->at : name, O_NOFOLLOW) != 0)
      return errno == ENOENT ? (ptrdiff_t)i : -1;
    if (again.dev != stack[i].dev || again.ino != stack[i].ino) {
      closedir(again.dir);
      errno = EBUSY;
      return -1;
    }
    stack[i].dir = again.dir;
    if (above) {
      closedir(above->dir);
      above->dir = NULL;
    }
  }
  return (ptrdiff_t)depth;
}

static int fsh_remove_tree_at(int top, const char *name) {
  struct fsh_doomed *stack = NULL;
  size_t depth = 0, room = 0;
  int parent = top, result = -1;
  const char *entry = name;
  int enter = 1;
  for (;;) {
    if (enter) {
      if (depth == room) {
        room = room * 2 + 16;
        struct fsh_doomed *more = realloc(stack, room * sizeof *stack);
        if (!more) break;
        stack = more;
      }
      if (fsh_doomed_enter(&stack[depth], parent, entry) == 0) {
        if (depth >= FSH_DOOMED_OPEN && stack[depth - FSH_DOOMED_OPEN].dir) {
          closedir(stack[depth - FSH_DOOMED_OPEN].dir);
          stack[depth - FSH_DOOMED_OPEN].dir = NULL;
        }
        depth++;
      } else {
        // One that can't be listed is still removed when it is empty.
        int failed = errno;
        if (fsh_remove_at(parent, entry, AT_REMOVEDIR) != 0) {
          if (failed == EMFILE || failed == ENFILE || failed == ENOMEM) errno = failed;
          break;
        }
        if (depth > 0) stack[depth - 1].at += strlen(entry) + 1;
      }
    }
    if (depth == 0) {
      result = 0;
      break;
    }
    struct fsh_doomed *f = &stack[depth - 1];
    if (f->at < f->size) {
      parent = dirfd(f->dir);
      entry = f->names + f->at;
      struct stat st;
      int there = fstatat(parent, entry, &st, AT_SYMLINK_NOFOLLOW) == 0;
      if (!there && errno != ENOENT) break;
      enter = there && S_ISDIR(st.st_mode);
      if (enter) continue;
      if (there && fsh_remove_at(parent, entry, 0) != 0) break;
      f->at += strlen(entry) + 1;
      continue;
    }
    enter = 0;
    struct fsh_doomed *above = depth > 1 ? f - 1 : NULL;
    if (above && !above->dir) {
      struct fsh_doomed again = { 0 };
      if (fsh_doomed_open(&again, dirfd(f->dir), "..", 0) == 0 && again.dev == above->dev && again.ino == above->ino) {
        above->dir = again.dir;
      } else {
        if (again.dir) closedir(again.dir);
        ptrdiff_t left = fsh_doomed_again(stack, depth, top, name);
        if (left < 0) break;
        if ((size_t)left < depth) {
          while (depth > (size_t)left) fsh_doomed_free(&stack[--depth]);
          if (depth > 0) stack[depth - 1].at += strlen(stack[depth - 1].names + stack[depth - 1].at) + 1;
          continue;
        }
      }
    }
    fsh_doomed_free(f);
    depth--;
    if (fsh_remove_at(above ? dirfd(above->dir) : top, above ? above->names + above->at : name, AT_REMOVEDIR) != 0) break;
    if (above) above->at += strlen(above->names + above->at) + 1;
  }
  while (depth > 0) fsh_doomed_free(&stack[--depth]);
  int failed = errno;
  free(stack);
  errno = failed;
  return result;
}

// The directory holding the tree is opened too, so the tree's own name is looked up in one place.
// A '/' after the name would follow a link put there meanwhile, so it stays only when 'link' says
// the name was a link to begin with, whose target is what it means.
static int fsh_remove_tree(const char *path, int link) {
  size_t end = strlen(path);
  while (end > 0 && path[end - 1] == '/') end--;
  size_t base = end;
  while (base > 0 && path[base - 1] != '/') base--;
  if (end == 0) return fsh_remove_tree_at(AT_FDCWD, path);
  int top = AT_FDCWD, result = -1;
  char *above = strndup(path, base), *name = strndup(path + base, end - base);
  if (above && name && (base == 0 || (top = open(above, FSH_O_LOOKUP | O_DIRECTORY | O_CLOEXEC)) >= 0))
    result = fsh_remove_tree_at(top, link ? path + base : name);
  int failed = errno;
  if (top >= 0) close(top);
  free(above);
  free(name);
  errno = failed;
  return result;
}
#endif

// Whether a path ending in '/' names a link, which the '/' has every call follow.
static int fsh_linked(char *path) {
  size_t end = strlen(path);
  while (end > 0 && path[end - 1] == '/') end--;
  if (end == 0 || !path[end]) return 0;
  struct stat st;
  path[end] = 0;
  int link = lstat(path, &st) == 0 && S_ISLNK(st.st_mode);
  path[end] = '/';
  return link;
}

// rmSync: a file, or with recursive a directory and all inside it; force passes over a missing
// path. A directory given without recursive has its own message.
int32_t fsh_rt_fs_rm(fsh_str *path, int32_t recursive, int32_t force, fsh_str **error) {
  char *c = fsh_rt_str_cstring(path);
  if (!c) return fsh_fs_failed(error, EINVAL, "lstat", "");
  if (FSH_VIRTUAL) {
    fsh_sim_fs_ensure();
    fsh_sim_inode *node = NULL, *parent = NULL;
    char *leaf = NULL;
    int trailing = 0;
    int r = fsh_sim_fs_resolve(c, 0, 1, &node, &parent, &leaf, &trailing);
    int32_t result = 1;
    if (r < 0 || !node) {
      int err = r < 0 ? -r : ENOENT;
      if (!(force && err == ENOENT)) result = fsh_fs_failed(error, err, "lstat", c);
    } else if (node->kind == FSH_SIM_INODE_DIR && !recursive) {
      size_t size = strlen(c) + 64;
      char *message = fsh_rt_alloc(size);
      snprintf(message, size, "Path is a directory: rm returned EISDIR (is a directory) %s", c);
      result = fsh_io_parts(error, message, "ERR_FS_EISDIR", "rm", c);
      fsh_rt_free(message);
    } else if (node->kind == FSH_SIM_INODE_DIR) {
      if (fsh_sim_fs_should_io_error()) {
        result = fsh_fs_failed(error, EIO, "rm", c);
      } else if (node == fsh_sim_fs_root || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
        result = fsh_fs_failed(error, EBUSY, "rm", c);
      } else {
        fsh_sim_fs_remove_recursive(node);
        int64_t idx = fsh_sim_dir_find_idx(parent, leaf, strlen(leaf));
        if (idx >= 0) fsh_sim_dir_remove_idx(parent, idx);
      }
    } else {
      int err = fsh_sim_fs_unlink_c(c);
      if (err != 0) result = fsh_fs_failed(error, err, "rm", c);
    }
    free(leaf);
    fsh_rt_free(c);
    return result;
  }
  struct stat st;
  int32_t result = 1;
  int link = fsh_linked(c);
  if (lstat(c, &st) != 0) {
    if (!(force && errno == ENOENT)) result = fsh_fs_failed(error, errno, "lstat", c);
  } else if (S_ISDIR(st.st_mode) && !recursive) {
    size_t size = strlen(c) + 64;
    char *message = fsh_rt_alloc(size);
    snprintf(message, size, "Path is a directory: rm returned EISDIR (is a directory) %s", c);
    result = fsh_io_parts(error, message, "ERR_FS_EISDIR", "rm", c);
    fsh_rt_free(message);
  } else if ((S_ISDIR(st.st_mode) ? fsh_remove_tree(c, link) : unlink(c)) != 0) {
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


// A dev build's test for a request whose handler panicked under serve: <root>/tests/panics/<name>,
// its directories made as needed. Created exclusively, so a panic already written keeps its file.
// 1 when written, 0 when the file was there, -1 when it couldn't be.
int64_t fsh_rt_panic_test_write(const char *root, const char *name, const uint8_t *text, int64_t length) {
  size_t n = strlen(root) + strlen(name) + 16;
  char *path = fsh_rt_alloc(n);
  snprintf(path, n, "%s/tests", root);
  mkdir(path, 0777);
  snprintf(path, n, "%s/tests/panics", root);
  mkdir(path, 0777);
  snprintf(path, n, "%s/tests/panics/%s", root, name);
  int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
  int failure = errno;
  fsh_rt_free(path);
  if (fd < 0) return failure == EEXIST ? 0 : -1;
  int64_t done = 0;
  while (done < length) {
    ssize_t w = write(fd, text + done, (size_t)(length - done));
    if (w <= 0) break;
    done += w;
  }
  close(fd);
  return done == length ? 1 : -1;
}
