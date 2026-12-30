// Deterministic in-memory simulated filesystem for simulation mode (FISH_SIM_SEED).
// Active only when FSH_VIRTUAL is true; zero overhead and untouched host disk otherwise.

#define FSH_SIM_FD_BASE 3
#define FSH_SIM_SYMLOOP_MAX 40
#define FSH_SIM_INODE_FILE 1
#define FSH_SIM_INODE_DIR  2
#define FSH_SIM_INODE_LINK 3
#define FSH_SIM_INODE_SOCK 4

void fsh_rt_sim_advance(int64_t ms);

typedef struct fsh_sim_inode fsh_sim_inode;

typedef struct {
  char *name;
  fsh_sim_inode *node;
} fsh_sim_dirent;

struct fsh_sim_inode {
  int64_t ino;
  int32_t kind;
  uint32_t mode;
  int64_t nlink;
  int64_t open_refs;
  fsh_sim_inode *parent;
  double atime_ms;
  double mtime_ms;
  double ctime_ms;
  double birthtime_ms;
  uint8_t *data;
  int64_t size;
  int64_t cap;
  fsh_sim_dirent *entries;
  int64_t entry_count;
  int64_t entry_cap;
  int32_t lock_kind;
  int32_t lock_count;
  fsh_sim_inode *prev_live;
  fsh_sim_inode *next_live;
};

typedef struct {
  int32_t used;
  fsh_sim_inode *inode;
  int64_t flags;
  int64_t offset;
  int32_t lock_held;
} fsh_sim_fd;

static int32_t fsh_sim_fs_inited = 0;
static fsh_sim_inode *fsh_sim_fs_root = NULL;
static fsh_sim_inode *fsh_sim_fs_cwd_node = NULL;
static char *fsh_sim_fs_cwd_path = NULL;
static fsh_sim_inode *fsh_sim_fs_live = NULL;
static int64_t fsh_sim_fs_next_ino = 1;
static int64_t fsh_sim_fs_total_bytes = 0;
static fsh_sim_fd *fsh_sim_fs_fds = NULL;
static int64_t fsh_sim_fs_fd_cap = 0;
static uint64_t fsh_sim_fs_rng[4];

// Injectable filesystem faults.
static int32_t fsh_sim_fs_disk_full = 0;
static int64_t fsh_sim_fs_disk_limit = -1;
static double fsh_sim_fs_io_error_rate = 0.0;
static double fsh_sim_fs_partial_write_rate = 0.0;
static int64_t fsh_sim_fs_slow_fsync_min_ms = 0;
static int64_t fsh_sim_fs_slow_fsync_max_ms = 0;

static double fsh_sim_fs_now_ms(void) {
  return (double)FSH_SIM_EPOCH_MS + (double)fsh_sim_now_ns / 1e6;
}

static int fsh_sim_fs_should_io_error(void) {
  if (fsh_sim_fs_io_error_rate <= 0.0) return 0;
  if (fsh_sim_fs_io_error_rate >= 1.0) return 1;
  return fsh_sim_next_f64(fsh_sim_fs_rng) < fsh_sim_fs_io_error_rate;
}

static void fsh_sim_fs_apply_fsync_delay(void) {
  if (fsh_sim_fs_slow_fsync_min_ms <= 0 && fsh_sim_fs_slow_fsync_max_ms <= 0) return;
  int64_t lo = fsh_sim_fs_slow_fsync_min_ms;
  int64_t hi = fsh_sim_fs_slow_fsync_max_ms < lo ? lo : fsh_sim_fs_slow_fsync_max_ms;
  int64_t delay = lo;
  if (hi > lo) {
    uint64_t span = (uint64_t)(hi - lo) + 1ULL;
    delay = lo + (int64_t)(fsh_sim_next_u64(fsh_sim_fs_rng) % span);
  }
  if (delay > 0) fsh_rt_sim_advance(delay);
}

static fsh_sim_inode *fsh_sim_inode_new(int32_t kind, uint32_t mode) {
  fsh_sim_inode *node = fsh_xcalloc(1, sizeof *node);
  node->ino = fsh_sim_fs_next_ino++;
  node->kind = kind;
  node->mode = mode & 07777;
  double now = fsh_sim_fs_now_ms();
  node->atime_ms = now;
  node->mtime_ms = now;
  node->ctime_ms = now;
  node->birthtime_ms = now;
  node->next_live = fsh_sim_fs_live;
  if (fsh_sim_fs_live) fsh_sim_fs_live->prev_live = node;
  fsh_sim_fs_live = node;
  return node;
}

static void fsh_sim_inode_destroy(fsh_sim_inode *node) {
  if (!node) return;
  if (node->kind == FSH_SIM_INODE_FILE) {
    fsh_sim_fs_total_bytes -= node->size;
    if (fsh_sim_fs_total_bytes < 0) fsh_sim_fs_total_bytes = 0;
  }
  if (node->prev_live) node->prev_live->next_live = node->next_live;
  else fsh_sim_fs_live = node->next_live;
  if (node->next_live) node->next_live->prev_live = node->prev_live;
  free(node->data);
  for (int64_t i = 0; i < node->entry_count; i++) free(node->entries[i].name);
  free(node->entries);
  free(node);
}

static void fsh_sim_inode_maybe_free(fsh_sim_inode *node) {
  if (!node) return;
  if (node->nlink <= 0 && node->open_refs <= 0) fsh_sim_inode_destroy(node);
}

static int64_t fsh_sim_dir_find_idx(const fsh_sim_inode *dir, const char *name, size_t len) {
  for (int64_t i = 0; i < dir->entry_count; i++) {
    if (strlen(dir->entries[i].name) == len && memcmp(dir->entries[i].name, name, len) == 0) return i;
  }
  return -1;
}

static void fsh_sim_dir_add(fsh_sim_inode *dir, const char *name, fsh_sim_inode *child) {
  if (dir->entry_count == dir->entry_cap) {
    int64_t cap = dir->entry_cap ? dir->entry_cap * 2 : 8;
    dir->entries = fsh_xrealloc(dir->entries, (size_t)cap * sizeof(fsh_sim_dirent));
    dir->entry_cap = cap;
  }
  size_t n = strlen(name);
  char *copy = fsh_xmalloc(n + 1);
  memcpy(copy, name, n + 1);
  dir->entries[dir->entry_count].name = copy;
  dir->entries[dir->entry_count].node = child;
  dir->entry_count++;
  if (child->kind == FSH_SIM_INODE_DIR) {
    child->parent = dir;
    dir->nlink++;
  }
  child->nlink++;
  double now = fsh_sim_fs_now_ms();
  dir->mtime_ms = now;
  dir->ctime_ms = now;
}

static void fsh_sim_dir_remove_idx(fsh_sim_inode *dir, int64_t idx) {
  fsh_sim_inode *child = dir->entries[idx].node;
  free(dir->entries[idx].name);
  dir->entries[idx] = dir->entries[--dir->entry_count];
  if (child->kind == FSH_SIM_INODE_DIR) {
    child->parent = NULL;
    if (dir->nlink > 0) dir->nlink--;
    if (child->nlink > 0) child->nlink--;
  }
  if (child->nlink > 0) child->nlink--;
  double now = fsh_sim_fs_now_ms();
  dir->mtime_ms = now;
  dir->ctime_ms = now;
  child->ctime_ms = now;
  fsh_sim_inode_maybe_free(child);
}

static void fsh_sim_fs_free(void) {
  free(fsh_sim_fs_fds);
  fsh_sim_fs_fds = NULL;
  fsh_sim_fs_fd_cap = 0;
  free(fsh_sim_fs_cwd_path);
  fsh_sim_fs_cwd_path = NULL;
  fsh_sim_fs_cwd_node = NULL;
  fsh_sim_fs_root = NULL;
  while (fsh_sim_fs_live) {
    fsh_sim_inode_destroy(fsh_sim_fs_live);
  }
  fsh_sim_fs_next_ino = 1;
  fsh_sim_fs_total_bytes = 0;
  fsh_sim_fs_inited = 0;
}

static void fsh_sim_fs_ensure(void) {
  if (fsh_sim_fs_inited) return;
  fsh_sim_fs_inited = 1;
  uint64_t sf = fsh_sim_seed_val ^ 0x517cc1b727220a95ULL;
  for (int i = 0; i < 4; i++) fsh_sim_fs_rng[i] = fsh_sim_splitmix64(&sf);
  fsh_sim_fs_next_ino = 1;
  fsh_sim_fs_total_bytes = 0;
  fsh_sim_fs_root = fsh_sim_inode_new(FSH_SIM_INODE_DIR, 0755);
  fsh_sim_fs_root->parent = fsh_sim_fs_root;
  fsh_sim_fs_root->nlink = 2;
  fsh_sim_fs_root->open_refs = 1;
  // Pre-create /tmp so tempFile() and mkdtempSync("/tmp/...") work out of the box.
  fsh_sim_inode *tmp = fsh_sim_inode_new(FSH_SIM_INODE_DIR, 0777);
  tmp->nlink = 1; // fsh_sim_dir_add increments to 2
  fsh_sim_dir_add(fsh_sim_fs_root, "tmp", tmp);
  fsh_sim_fs_cwd_node = fsh_sim_fs_root;
  fsh_sim_fs_cwd_node->open_refs++;
  fsh_sim_fs_cwd_path = fsh_xmalloc(2);
  fsh_sim_fs_cwd_path[0] = '/';
  fsh_sim_fs_cwd_path[1] = '\0';
}

// Resolve a path against the in-memory filesystem.
// Returns 0 on success or -errno on failure.
static int fsh_sim_fs_resolve(
  const char *path,
  int follow_last,
  int want_parent,
  fsh_sim_inode **out_node,
  fsh_sim_inode **out_parent,
  char **out_leaf,
  int *out_trailing
) {
  fsh_sim_fs_ensure();
  if (out_node) *out_node = NULL;
  if (out_parent) *out_parent = NULL;
  if (out_leaf) *out_leaf = NULL;
  if (out_trailing) *out_trailing = 0;
  if (!path || !path[0]) return -ENOENT;

  fsh_sim_inode *cur = path[0] == '/' ? fsh_sim_fs_root : fsh_sim_fs_cwd_node;
  size_t wlen = strlen(path);
  char *work = fsh_xmalloc(wlen + 1);
  memcpy(work, path, wlen + 1);
  size_t pos = 0;
  int symlinks = 0;

  for (;;) {
    int trailing = (wlen > 0 && work[wlen - 1] == '/');
    while (pos < wlen && work[pos] == '/') pos++;
    if (pos == wlen) {
      // Path resolved to cur (e.g. "/" or trailing "/." / "/..").
      if (trailing && cur->kind != FSH_SIM_INODE_DIR) {
        free(work);
        return -ENOTDIR;
      }
      if (out_node) *out_node = cur;
      if (out_parent) *out_parent = cur->parent ? cur->parent : fsh_sim_fs_root;
      if (out_leaf) {
        char *dot = fsh_xmalloc(2);
        dot[0] = '.';
        dot[1] = '\0';
        *out_leaf = dot;
      }
      if (out_trailing) *out_trailing = trailing;
      free(work);
      return 0;
    }
    if (cur->kind != FSH_SIM_INODE_DIR) {
      free(work);
      return -ENOTDIR;
    }
    size_t start = pos;
    while (pos < wlen && work[pos] != '/') pos++;
    size_t clen = pos - start;
    const char *comp = work + start;
    size_t next = pos;
    while (next < wlen && work[next] == '/') next++;
    int is_last = (next == wlen);

    if (clen == 1 && comp[0] == '.') {
      if (is_last) {
        if (out_node) *out_node = cur;
        if (out_parent) *out_parent = cur;
        if (out_leaf) {
          char *dot = fsh_xmalloc(2);
          dot[0] = '.';
          dot[1] = '\0';
          *out_leaf = dot;
        }
        if (out_trailing) *out_trailing = trailing;
        free(work);
        return 0;
      }
      pos = next;
      continue;
    }
    if (clen == 2 && comp[0] == '.' && comp[1] == '.') {
      fsh_sim_inode *up = cur->parent ? cur->parent : fsh_sim_fs_root;
      if (is_last) {
        if (out_node) *out_node = up;
        if (out_parent) *out_parent = cur;
        if (out_leaf) {
          char *dd = fsh_xmalloc(3);
          dd[0] = '.';
          dd[1] = '.';
          dd[2] = '\0';
          *out_leaf = dd;
        }
        if (out_trailing) *out_trailing = trailing;
        free(work);
        return 0;
      }
      cur = up;
      pos = next;
      continue;
    }

    int64_t idx = fsh_sim_dir_find_idx(cur, comp, clen);
    if (idx < 0) {
      if (is_last && want_parent) {
        if (out_parent) *out_parent = cur;
        if (out_leaf) {
          char *leaf = fsh_xmalloc(clen + 1);
          memcpy(leaf, comp, clen);
          leaf[clen] = '\0';
          *out_leaf = leaf;
        }
        if (out_trailing) *out_trailing = trailing;
        free(work);
        return 0;
      }
      free(work);
      return -ENOENT;
    }

    fsh_sim_inode *child = cur->entries[idx].node;
    if (child->kind == FSH_SIM_INODE_LINK && (!is_last || trailing || follow_last)) {
      if (++symlinks > FSH_SIM_SYMLOOP_MAX) {
        free(work);
        return -ELOOP;
      }
      const char *target = child->data ? (const char *)child->data : "";
      size_t tlen = (size_t)child->size;
      size_t rlen = is_last ? 0 : (wlen - next);
      size_t nlen = tlen + (is_last ? (trailing ? 1 : 0) : (1 + rlen));
      char *nwork = fsh_xmalloc(nlen + 1);
      size_t at = 0;
      memcpy(nwork + at, target, tlen);
      at += tlen;
      if (!is_last) {
        nwork[at++] = '/';
        memcpy(nwork + at, work + next, rlen);
        at += rlen;
      } else if (trailing) {
        nwork[at++] = '/';
      }
      nwork[at] = '\0';
      if (tlen > 0 && target[0] == '/') cur = fsh_sim_fs_root;
      free(work);
      work = nwork;
      wlen = at;
      pos = 0;
      continue;
    }

    if (is_last) {
      if (trailing && child->kind != FSH_SIM_INODE_DIR) {
        free(work);
        return -ENOTDIR;
      }
      if (out_node) *out_node = child;
      if (out_parent) *out_parent = cur;
      if (out_leaf) {
        char *leaf = fsh_xmalloc(clen + 1);
        memcpy(leaf, comp, clen);
        leaf[clen] = '\0';
        *out_leaf = leaf;
      }
      if (out_trailing) *out_trailing = trailing;
      free(work);
      return 0;
    }
    cur = child;
    pos = next;
  }
}

static int fsh_sim_fs_is_ancestor(const fsh_sim_inode *anc, const fsh_sim_inode *desc) {
  const fsh_sim_inode *p = desc;
  while (p) {
    if (p == anc) return 1;
    if (p == fsh_sim_fs_root || p->parent == p) break;
    p = p->parent;
  }
  return 0;
}

static fsh_sim_fd *fsh_sim_fd_get(int64_t fd) {
  if (fd < FSH_SIM_FD_BASE) return NULL;
  int64_t slot = fd - FSH_SIM_FD_BASE;
  if (slot >= fsh_sim_fs_fd_cap) return NULL;
  if (!fsh_sim_fs_fds[slot].used) return NULL;
  return &fsh_sim_fs_fds[slot];
}

static int64_t fsh_sim_fd_alloc(fsh_sim_inode *node, int64_t flags) {
  int64_t slot = -1;
  for (int64_t i = 0; i < fsh_sim_fs_fd_cap; i++) {
    if (!fsh_sim_fs_fds[i].used) {
      slot = i;
      break;
    }
  }
  if (slot < 0) {
    int64_t old = fsh_sim_fs_fd_cap;
    int64_t cap = old ? old * 2 : 32;
    fsh_sim_fs_fds = fsh_xrealloc(fsh_sim_fs_fds, (size_t)cap * sizeof(fsh_sim_fd));
    memset(fsh_sim_fs_fds + old, 0, (size_t)(cap - old) * sizeof(fsh_sim_fd));
    fsh_sim_fs_fd_cap = cap;
    slot = old;
  }
  fsh_sim_fs_fds[slot].used = 1;
  fsh_sim_fs_fds[slot].inode = node;
  fsh_sim_fs_fds[slot].flags = flags;
  fsh_sim_fs_fds[slot].offset = 0;
  fsh_sim_fs_fds[slot].lock_held = 0;
  node->open_refs++;
  return slot + FSH_SIM_FD_BASE;
}

static void fsh_sim_stat_fill(const fsh_sim_inode *node, int64_t *out, double *times) {
  uint32_t ft = node->kind == FSH_SIM_INODE_FILE ? S_IFREG
    : node->kind == FSH_SIM_INODE_DIR ? S_IFDIR
    : node->kind == FSH_SIM_INODE_LINK ? S_IFLNK
    : node->kind == FSH_SIM_INODE_SOCK ? S_IFSOCK : 0;
  out[0] = node->size;
  out[1] = (int64_t)(ft | (node->mode & 07777));
  out[2] = node->kind == FSH_SIM_INODE_SOCK ? 0 : node->kind;
  out[3] = node->nlink;
  out[4] = 1; // deterministic dev
  out[5] = node->ino;
  out[6] = 0; // deterministic uid
  out[7] = 0; // deterministic gid
  times[0] = node->mtime_ms;
  times[1] = node->atime_ms;
  times[2] = node->ctime_ms;
  times[3] = node->birthtime_ms;
}

// Compute canonical absolute path of a directory/file node by walking path with symlink expansion.
static int fsh_sim_fs_realpath_c(const char *path, char **out) {
  fsh_sim_fs_ensure();
  if (!path || !path[0]) return -ENOENT;
  size_t cap = 256;
  char *canon = fsh_xmalloc(cap);
  size_t clen = 0;
  fsh_sim_inode *cur = NULL;
  if (path[0] == '/') {
    cur = fsh_sim_fs_root;
  } else {
    cur = fsh_sim_fs_cwd_node;
    size_t cwd_n = strlen(fsh_sim_fs_cwd_path);
    if (cwd_n > 1) {
      if (cwd_n + 1 > cap) {
        cap = cwd_n + 256;
        canon = fsh_xrealloc(canon, cap);
      }
      memcpy(canon, fsh_sim_fs_cwd_path, cwd_n);
      clen = cwd_n;
    }
  }
  size_t wlen = strlen(path);
  char *work = fsh_xmalloc(wlen + 1);
  memcpy(work, path, wlen + 1);
  size_t pos = 0;
  int symlinks = 0;

  for (;;) {
    int trailing = (wlen > 0 && work[wlen - 1] == '/');
    while (pos < wlen && work[pos] == '/') pos++;
    if (pos == wlen) {
      if (trailing && cur->kind != FSH_SIM_INODE_DIR) {
        free(work);
        free(canon);
        return -ENOTDIR;
      }
      break;
    }
    if (cur->kind != FSH_SIM_INODE_DIR) {
      free(work);
      free(canon);
      return -ENOTDIR;
    }
    size_t start = pos;
    while (pos < wlen && work[pos] != '/') pos++;
    size_t len = pos - start;
    const char *comp = work + start;
    size_t next = pos;
    while (next < wlen && work[next] == '/') next++;
    int is_last = (next == wlen);

    if (len == 1 && comp[0] == '.') {
      pos = next;
      continue;
    }
    if (len == 2 && comp[0] == '.' && comp[1] == '.') {
      cur = cur->parent ? cur->parent : fsh_sim_fs_root;
      while (clen > 0 && canon[clen - 1] != '/') clen--;
      if (clen > 0) clen--;
      pos = next;
      continue;
    }
    int64_t idx = fsh_sim_dir_find_idx(cur, comp, len);
    if (idx < 0) {
      free(work);
      free(canon);
      return -ENOENT;
    }
    fsh_sim_inode *child = cur->entries[idx].node;
    if (child->kind == FSH_SIM_INODE_LINK) {
      if (++symlinks > FSH_SIM_SYMLOOP_MAX) {
        free(work);
        free(canon);
        return -ELOOP;
      }
      const char *target = child->data ? (const char *)child->data : "";
      size_t tlen = (size_t)child->size;
      size_t rlen = is_last ? 0 : (wlen - next);
      size_t nlen = tlen + (is_last ? (trailing ? 1 : 0) : (1 + rlen));
      char *nwork = fsh_xmalloc(nlen + 1);
      size_t at = 0;
      memcpy(nwork + at, target, tlen);
      at += tlen;
      if (!is_last) {
        nwork[at++] = '/';
        memcpy(nwork + at, work + next, rlen);
        at += rlen;
      } else if (trailing) {
        nwork[at++] = '/';
      }
      nwork[at] = '\0';
      if (tlen > 0 && target[0] == '/') {
        cur = fsh_sim_fs_root;
        clen = 0;
      }
      free(work);
      work = nwork;
      wlen = at;
      pos = 0;
      continue;
    }
    if (clen + 1 + len + 1 > cap) {
      cap = (clen + 1 + len + 1) * 2;
      canon = fsh_xrealloc(canon, cap);
    }
    canon[clen++] = '/';
    memcpy(canon + clen, comp, len);
    clen += len;
    cur = child;
    if (is_last && trailing && cur->kind != FSH_SIM_INODE_DIR) {
      free(work);
      free(canon);
      return -ENOTDIR;
    }
    pos = next;
  }
  free(work);
  if (clen == 0) canon[clen++] = '/';
  canon[clen] = '\0';
  *out = canon;
  return 0;
}

static const char *fsh_sim_fs_cwd(void) {
  fsh_sim_fs_ensure();
  return fsh_sim_fs_cwd_path;
}

static int64_t fsh_sim_fs_chdir(const char *path) {
  fsh_sim_fs_ensure();
  if (!path || !path[0]) return -ENOENT;
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, 1, 0, &node, NULL, NULL, NULL);
  if (r < 0) return r;
  if (node->kind != FSH_SIM_INODE_DIR) return -ENOTDIR;
  char *canon = NULL;
  r = fsh_sim_fs_realpath_c(path, &canon);
  if (r < 0) return r;
  node->open_refs++;
  if (fsh_sim_fs_cwd_node) {
    fsh_sim_fs_cwd_node->open_refs--;
    fsh_sim_inode_maybe_free(fsh_sim_fs_cwd_node);
  }
  fsh_sim_fs_cwd_node = node;
  free(fsh_sim_fs_cwd_path);
  fsh_sim_fs_cwd_path = canon;
  return 0;
}

static int64_t fsh_sim_fs_open(const char *path, int64_t flags, int64_t mode) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return -EIO;
  int nofollow = (flags & O_NOFOLLOW) != 0;
  int creat = (flags & O_CREAT) != 0;
  int excl = (flags & O_EXCL) != 0;
  int trunc = (flags & O_TRUNC) != 0;
  int acc = (int)(flags & O_ACCMODE);
  int want_write = (acc == O_WRONLY || acc == O_RDWR);

  fsh_sim_inode *node = NULL;
  fsh_sim_inode *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;

  if (creat && excl) {
    int r = fsh_sim_fs_resolve(path, 0, 1, &node, &parent, &leaf, &trailing);
    if (r < 0) return r;
    if (node != NULL) {
      free(leaf);
      return -EEXIST;
    }
    if (trailing || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
      free(leaf);
      return -EISDIR;
    }
    if (fsh_sim_fs_disk_full) {
      free(leaf);
      return -ENOSPC;
    }
    fsh_sim_inode *created = fsh_sim_inode_new(FSH_SIM_INODE_FILE, (uint32_t)(mode & 0777 & ~0022));
    fsh_sim_dir_add(parent, leaf, created);
    free(leaf);
    return fsh_sim_fd_alloc(created, flags);
  }

  if (nofollow) {
    int r = fsh_sim_fs_resolve(path, 0, creat ? 1 : 0, &node, &parent, &leaf, &trailing);
    if (r < 0) return r;
    if (node && node->kind == FSH_SIM_INODE_LINK) {
      free(leaf);
      return -ELOOP;
    }
  } else {
    int r = fsh_sim_fs_resolve(path, 1, creat ? 1 : 0, &node, &parent, &leaf, &trailing);
    if (r < 0) {
      // Handle O_CREAT through a dangling symlink: resolve without following last, then resolve symlink target with want_parent.
      if (creat && r == -ENOENT) {
        fsh_sim_inode *ln = NULL;
        int r2 = fsh_sim_fs_resolve(path, 0, 0, &ln, NULL, NULL, NULL);
        if (r2 == 0 && ln && ln->kind == FSH_SIM_INODE_LINK) {
          const char *target = ln->data ? (const char *)ln->data : "";
          r = fsh_sim_fs_resolve(target, 1, 1, &node, &parent, &leaf, &trailing);
        }
      }
      if (r < 0) return r;
    }
  }

  if (node == NULL) {
    if (!creat) {
      free(leaf);
      return -ENOENT;
    }
    if (trailing || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
      free(leaf);
      return -EISDIR;
    }
    if (fsh_sim_fs_disk_full) {
      free(leaf);
      return -ENOSPC;
    }
    fsh_sim_inode *created = fsh_sim_inode_new(FSH_SIM_INODE_FILE, (uint32_t)(mode & 0777 & ~0022));
    fsh_sim_dir_add(parent, leaf, created);
    free(leaf);
    return fsh_sim_fd_alloc(created, flags);
  }
  free(leaf);

  if (node->kind == FSH_SIM_INODE_SOCK) return -ENXIO;
  if (node->kind == FSH_SIM_INODE_DIR) {
    if (want_write || trunc) return -EISDIR;
  }
#ifdef O_DIRECTORY
  if ((flags & O_DIRECTORY) && node->kind != FSH_SIM_INODE_DIR) return -ENOTDIR;
#endif
  if (trunc && want_write && node->kind == FSH_SIM_INODE_FILE) {
    fsh_sim_fs_total_bytes -= node->size;
    if (fsh_sim_fs_total_bytes < 0) fsh_sim_fs_total_bytes = 0;
    node->size = 0;
    double now = fsh_sim_fs_now_ms();
    node->mtime_ms = now;
    node->ctime_ms = now;
  }
  return fsh_sim_fd_alloc(node, flags);
}

static int64_t fsh_sim_fs_read(int64_t fd, uint8_t *at, int64_t length, int64_t position) {
  fsh_sim_fs_ensure();
  fsh_sim_fd *f = fsh_sim_fd_get(fd);
  if (!f) return -EBADF;
  if ((f->flags & O_ACCMODE) == O_WRONLY) return -EBADF;
  if (f->inode->kind == FSH_SIM_INODE_DIR) return -EISDIR;
  if (fsh_sim_fs_should_io_error()) return -EIO;
  if (length <= 0) return 0;
  int64_t pos = position < 0 ? f->offset : position;
  if (pos < 0) return -EINVAL;
  if (pos >= f->inode->size) return 0;
  int64_t avail = f->inode->size - pos;
  int64_t n = length < avail ? length : avail;
  memcpy(at, f->inode->data + pos, (size_t)n);
  if (position < 0) f->offset = pos + n;
  f->inode->atime_ms = fsh_sim_fs_now_ms();
  return n;
}

static int64_t fsh_sim_fs_write(int64_t fd, const uint8_t *at, int64_t length, int64_t position) {
  fsh_sim_fs_ensure();
  fsh_sim_fd *f = fsh_sim_fd_get(fd);
  if (!f) return -EBADF;
  int acc = (int)(f->flags & O_ACCMODE);
  if (acc != O_WRONLY && acc != O_RDWR) return -EBADF;
  if (f->inode->kind == FSH_SIM_INODE_DIR) return -EISDIR;
  if (fsh_sim_fs_should_io_error()) return -EIO;
  if (length < 0) return -EINVAL;
  if (length == 0) return 0;
  if (fsh_sim_fs_disk_full) return -ENOSPC;

  int64_t to_write = length;
  if (fsh_sim_fs_partial_write_rate > 0.0 && to_write > 1) {
    if (fsh_sim_fs_partial_write_rate >= 1.0 || fsh_sim_next_f64(fsh_sim_fs_rng) < fsh_sim_fs_partial_write_rate) {
      to_write = 1 + (int64_t)(fsh_sim_next_u64(fsh_sim_fs_rng) % (uint64_t)(to_write - 1));
    }
  }

  int64_t pos = (f->flags & O_APPEND) ? f->inode->size : (position < 0 ? f->offset : position);
  if (pos < 0) return -EINVAL;
  if (pos > INT64_MAX - to_write) return -EFBIG;
  int64_t end = pos + to_write;
  int64_t new_size = end > f->inode->size ? end : f->inode->size;
  int64_t delta = new_size - f->inode->size;

  if (fsh_sim_fs_disk_limit >= 0 && delta > fsh_sim_fs_disk_limit - fsh_sim_fs_total_bytes) {
    int64_t room = fsh_sim_fs_disk_limit - fsh_sim_fs_total_bytes;
    int64_t max_end = room > 0 && f->inode->size <= INT64_MAX - room
      ? f->inode->size + room
      : (room > 0 ? INT64_MAX : f->inode->size);
    if (pos >= max_end) return -ENOSPC;
    int64_t fit = max_end - pos;
    if (fit <= 0) return -ENOSPC;
    if (fit < to_write) to_write = fit;
    new_size = pos + to_write > f->inode->size ? pos + to_write : f->inode->size;
    delta = new_size - f->inode->size;
  }

  if (new_size > f->inode->cap) {
    int64_t cap = f->inode->cap ? f->inode->cap : 64;
    while (cap < new_size) {
      if (cap > INT64_MAX / 2) {
        cap = new_size;
        break;
      }
      cap *= 2;
    }
    f->inode->data = fsh_xrealloc(f->inode->data, (size_t)cap);
    f->inode->cap = cap;
  }
  if (pos > f->inode->size) {
    memset(f->inode->data + f->inode->size, 0, (size_t)(pos - f->inode->size));
  }
  memcpy(f->inode->data + pos, at, (size_t)to_write);
  f->inode->size = new_size;
  fsh_sim_fs_total_bytes += delta;
  if (position < 0) f->offset = pos + to_write;
  double now = fsh_sim_fs_now_ms();
  f->inode->mtime_ms = now;
  f->inode->ctime_ms = now;
  if (f->flags & O_SYNC) fsh_sim_fs_apply_fsync_delay();
  return to_write;
}

static void fsh_sim_flock_release(fsh_sim_fd *f) {
  if (!f || !f->lock_held) return;
  fsh_sim_inode *node = f->inode;
  if (node->lock_count > 0) node->lock_count--;
  if (node->lock_count == 0) node->lock_kind = 0;
  f->lock_held = 0;
}

static int64_t fsh_sim_fs_fd_call(int64_t which, int64_t fd, int64_t value) {
  fsh_sim_fs_ensure();
  fsh_sim_fd *f = fsh_sim_fd_get(fd);
  if (!f) return -EBADF;
  fsh_sim_inode *node = f->inode;
  switch (which) {
    case 0: { // ftruncate
      int acc = (int)(f->flags & O_ACCMODE);
      if (acc != O_WRONLY && acc != O_RDWR) return -EINVAL;
      if (node->kind != FSH_SIM_INODE_FILE) return -EINVAL;
      if (fsh_sim_fs_should_io_error()) return -EIO;
      if (value < 0) return -EINVAL;
      if (value > node->size) {
        if (fsh_sim_fs_disk_full) return -ENOSPC;
        int64_t delta = value - node->size;
        if (fsh_sim_fs_disk_limit >= 0 && delta > fsh_sim_fs_disk_limit - fsh_sim_fs_total_bytes) return -ENOSPC;
        if (value > node->cap) {
          int64_t cap = node->cap ? node->cap : 64;
          while (cap < value) {
            if (cap > INT64_MAX / 2) {
              cap = value;
              break;
            }
            cap *= 2;
          }
          node->data = fsh_xrealloc(node->data, (size_t)cap);
          node->cap = cap;
        }
        memset(node->data + node->size, 0, (size_t)(value - node->size));
        fsh_sim_fs_total_bytes += delta;
      } else {
        fsh_sim_fs_total_bytes -= (node->size - value);
        if (fsh_sim_fs_total_bytes < 0) fsh_sim_fs_total_bytes = 0;
      }
      node->size = value;
      double now = fsh_sim_fs_now_ms();
      node->mtime_ms = now;
      node->ctime_ms = now;
      return 0;
    }
    case 1: { // fchmod
      node->mode = (uint32_t)(value & 07777);
      node->ctime_ms = fsh_sim_fs_now_ms();
      return 0;
    }
    case 2: // fsync
    case 4: { // fdatasync
      if (fsh_sim_fs_should_io_error()) return -EIO;
      fsh_sim_fs_apply_fsync_delay();
      return 0;
    }
    case 5: { // flock
      int op = (int)(value & 3);
      if (op == 3) {
        fsh_sim_flock_release(f);
        return 0;
      }
      if (f->lock_held == op) return 0;
      fsh_sim_flock_release(f);
      if (op == 1) { // shared
        if (node->lock_kind == 2) return -EAGAIN;
        node->lock_kind = 1;
        node->lock_count++;
        f->lock_held = 1;
        return 0;
      }
      if (op == 2) { // exclusive
        if (node->lock_count > 0) return -EAGAIN;
        node->lock_kind = 2;
        node->lock_count = 1;
        f->lock_held = 2;
        return 0;
      }
      return -EINVAL;
    }
    default: { // close
      fsh_sim_flock_release(f);
      f->used = 0;
      f->inode = NULL;
      node->open_refs--;
      fsh_sim_inode_maybe_free(node);
      return 0;
    }
  }
}

static int64_t fsh_sim_fs_fd_stat(int64_t fd, int64_t *out, double *times) {
  fsh_sim_fs_ensure();
  fsh_sim_fd *f = fsh_sim_fd_get(fd);
  if (!f) return -EBADF;
  fsh_sim_stat_fill(f->inode, out, times);
  return 0;
}

static int64_t fsh_sim_fs_path_stat(const char *path, int64_t follow, int64_t *out, double *times) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return -EIO;
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, follow ? 1 : 0, 0, &node, NULL, NULL, NULL);
  if (r < 0) return r;
  fsh_sim_stat_fill(node, out, times);
  return 0;
}

static int32_t fsh_sim_fs_fd_seekable(int64_t fd) {
  fsh_sim_fs_ensure();
  fsh_sim_fd *f = fsh_sim_fd_get(fd);
  return f && f->inode->kind == FSH_SIM_INODE_FILE ? 1 : 0;
}

static int64_t fsh_sim_fs_fd_move(int64_t fd, int64_t by, int64_t from) {
  fsh_sim_fs_ensure();
  fsh_sim_fd *f = fsh_sim_fd_get(fd);
  if (!f) return -1;
  int64_t at = f->offset;
  if (from >= 0 && at != from) return -2;
  if (by != 0) {
    if (by > 0 ? at > INT64_MAX - by : by < -at) return -1;
    at += by;
    f->offset = at;
  }
  return at;
}

static int fsh_sim_fs_mkdir_one(const char *path, uint32_t mode) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  fsh_sim_inode *node = NULL;
  fsh_sim_inode *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;
  int r = fsh_sim_fs_resolve(path, 0, 1, &node, &parent, &leaf, &trailing);
  if (r < 0) return -r;
  if (node != NULL) {
    free(leaf);
    return EEXIST;
  }
  if (!leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
    free(leaf);
    return EEXIST;
  }
  if (fsh_sim_fs_disk_full) {
    free(leaf);
    return ENOSPC;
  }
  fsh_sim_inode *dir = fsh_sim_inode_new(FSH_SIM_INODE_DIR, mode & 0777 & ~0022);
  dir->nlink = 1; // fsh_sim_dir_add increments to 2
  fsh_sim_dir_add(parent, leaf, dir);
  free(leaf);
  return 0;
}

static int fsh_sim_fs_unlink_c(const char *path) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  fsh_sim_inode *node = NULL;
  fsh_sim_inode *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;
  int r = fsh_sim_fs_resolve(path, 0, 1, &node, &parent, &leaf, &trailing);
  if (r < 0) return -r;
  if (!node) {
    free(leaf);
    return ENOENT;
  }
  if (node->kind == FSH_SIM_INODE_DIR) {
    free(leaf);
#ifdef __APPLE__
    return EPERM;
#else
    return EISDIR;
#endif
  }
  int64_t idx = fsh_sim_dir_find_idx(parent, leaf, strlen(leaf));
  free(leaf);
  if (idx < 0) return ENOENT;
  fsh_sim_dir_remove_idx(parent, idx);
  return 0;
}

static int fsh_sim_fs_rmdir_c(const char *path) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  fsh_sim_inode *node = NULL;
  fsh_sim_inode *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;
  int r = fsh_sim_fs_resolve(path, 0, 1, &node, &parent, &leaf, &trailing);
  if (r < 0) return -r;
  if (!node) {
    free(leaf);
    return ENOENT;
  }
  if (node == fsh_sim_fs_root || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
    free(leaf);
    return EBUSY;
  }
  if (node->kind != FSH_SIM_INODE_DIR) {
    free(leaf);
    return ENOTDIR;
  }
  if (node->entry_count > 0) {
    free(leaf);
    return ENOTEMPTY;
  }
  int64_t idx = fsh_sim_dir_find_idx(parent, leaf, strlen(leaf));
  free(leaf);
  if (idx < 0) return ENOENT;
  fsh_sim_dir_remove_idx(parent, idx);
  return 0;
}

static void fsh_sim_fs_remove_recursive(fsh_sim_inode *dir) {
  while (dir->entry_count > 0) {
    fsh_sim_inode *child = dir->entries[dir->entry_count - 1].node;
    if (child->kind == FSH_SIM_INODE_DIR) {
      fsh_sim_fs_remove_recursive(child);
    }
    fsh_sim_dir_remove_idx(dir, dir->entry_count - 1);
  }
}

static int fsh_sim_fs_rename_c(const char *from, const char *to) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  fsh_sim_inode *src = NULL, *src_parent = NULL;
  char *src_leaf = NULL;
  int src_trailing = 0;
  int r1 = fsh_sim_fs_resolve(from, 0, 1, &src, &src_parent, &src_leaf, &src_trailing);
  if (r1 < 0) return -r1;
  if (!src) {
    free(src_leaf);
    return ENOENT;
  }
  if (src == fsh_sim_fs_root || !src_leaf || strcmp(src_leaf, ".") == 0 || strcmp(src_leaf, "..") == 0) {
    free(src_leaf);
    return EINVAL;
  }
  if (src_trailing && src->kind != FSH_SIM_INODE_DIR) {
    free(src_leaf);
    return ENOTDIR;
  }

  fsh_sim_inode *dst = NULL, *dst_parent = NULL;
  char *dst_leaf = NULL;
  int dst_trailing = 0;
  int r2 = fsh_sim_fs_resolve(to, 0, 1, &dst, &dst_parent, &dst_leaf, &dst_trailing);
  if (r2 < 0) {
    free(src_leaf);
    return -r2;
  }
  if (dst == fsh_sim_fs_root || !dst_leaf || strcmp(dst_leaf, ".") == 0 || strcmp(dst_leaf, "..") == 0) {
    free(src_leaf);
    free(dst_leaf);
    return EBUSY;
  }
  if (dst_trailing && src->kind != FSH_SIM_INODE_DIR) {
    free(src_leaf);
    free(dst_leaf);
    return ENOTDIR;
  }
  if (src == dst) {
    free(src_leaf);
    free(dst_leaf);
    return 0;
  }
  if (src->kind == FSH_SIM_INODE_DIR && fsh_sim_fs_is_ancestor(src, dst_parent)) {
    free(src_leaf);
    free(dst_leaf);
    return EINVAL;
  }
  if (dst != NULL) {
    if (src->kind == FSH_SIM_INODE_DIR && dst->kind != FSH_SIM_INODE_DIR) {
      free(src_leaf);
      free(dst_leaf);
      return ENOTDIR;
    }
    if (src->kind != FSH_SIM_INODE_DIR && dst->kind == FSH_SIM_INODE_DIR) {
      free(src_leaf);
      free(dst_leaf);
      return EISDIR;
    }
    if (src->kind == FSH_SIM_INODE_DIR && dst->kind == FSH_SIM_INODE_DIR && dst->entry_count > 0) {
      free(src_leaf);
      free(dst_leaf);
      return ENOTEMPTY;
    }
    int64_t didx = fsh_sim_dir_find_idx(dst_parent, dst_leaf, strlen(dst_leaf));
    if (didx >= 0) fsh_sim_dir_remove_idx(dst_parent, didx);
  }

  // Keep src alive across remove + add.
  src->open_refs++;
  int64_t sidx = fsh_sim_dir_find_idx(src_parent, src_leaf, strlen(src_leaf));
  if (sidx >= 0) fsh_sim_dir_remove_idx(src_parent, sidx);
  if (src->kind == FSH_SIM_INODE_DIR) src->nlink++; // restore self-link '.' before dir_add
  fsh_sim_dir_add(dst_parent, dst_leaf, src);
  src->open_refs--;
  src->ctime_ms = fsh_sim_fs_now_ms();
  free(src_leaf);
  free(dst_leaf);
  return 0;
}

static int fsh_sim_fs_symlink_c(const char *target, const char *path) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  if (fsh_sim_fs_disk_full) return ENOSPC;
  fsh_sim_inode *node = NULL, *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;
  int r = fsh_sim_fs_resolve(path, 0, 1, &node, &parent, &leaf, &trailing);
  if (r < 0) return -r;
  if (node != NULL) {
    free(leaf);
    return EEXIST;
  }
  if (trailing || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
    free(leaf);
    return EEXIST;
  }
  fsh_sim_inode *ln = fsh_sim_inode_new(FSH_SIM_INODE_LINK, 0777);
  size_t len = strlen(target);
  ln->data = fsh_xmalloc(len + 1);
  memcpy(ln->data, target, len + 1);
  ln->size = (int64_t)len;
  ln->cap = (int64_t)len + 1;
  fsh_sim_dir_add(parent, leaf, ln);
  free(leaf);
  return 0;
}

static int fsh_sim_fs_link_c(const char *existing, const char *newpath) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  if (fsh_sim_fs_disk_full) return ENOSPC;
  fsh_sim_inode *target = NULL;
  int r1 = fsh_sim_fs_resolve(existing, 0, 0, &target, NULL, NULL, NULL);
  if (r1 < 0) return -r1;
  if (target->kind == FSH_SIM_INODE_DIR) return EPERM;
  fsh_sim_inode *node = NULL, *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;
  int r2 = fsh_sim_fs_resolve(newpath, 0, 1, &node, &parent, &leaf, &trailing);
  if (r2 < 0) return -r2;
  if (node != NULL) {
    free(leaf);
    return EEXIST;
  }
  if (trailing || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
    free(leaf);
    return EEXIST;
  }
  fsh_sim_dir_add(parent, leaf, target);
  target->ctime_ms = fsh_sim_fs_now_ms();
  free(leaf);
  return 0;
}

static int fsh_sim_fs_readlink_c(const char *path, char **out) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return EIO;
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, 0, 0, &node, NULL, NULL, NULL);
  if (r < 0) return -r;
  if (node->kind != FSH_SIM_INODE_LINK) return EINVAL;
  char *copy = fsh_xmalloc((size_t)node->size + 1);
  if (node->size > 0) memcpy(copy, node->data, (size_t)node->size);
  copy[node->size] = '\0';
  *out = copy;
  return 0;
}

static int fsh_sim_fs_access_c(const char *path, int64_t mode) {
  fsh_sim_fs_ensure();
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, 1, 0, &node, NULL, NULL, NULL);
  if (r < 0) return -r;
  if ((mode & R_OK) && !(node->mode & 0400)) return EACCES;
  if ((mode & W_OK) && !(node->mode & 0200)) return EACCES;
  if ((mode & X_OK) && !(node->mode & 0100)) return EACCES;
  return 0;
}

static int fsh_sim_fs_chmod_c(const char *path, int64_t mode) {
  fsh_sim_fs_ensure();
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, 1, 0, &node, NULL, NULL, NULL);
  if (r < 0) return -r;
  node->mode = (uint32_t)(mode & 07777);
  node->ctime_ms = fsh_sim_fs_now_ms();
  return 0;
}

static int fsh_sim_fs_utimes_c(const char *path, double atime_s, double mtime_s, int follow) {
  fsh_sim_fs_ensure();
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, follow ? 1 : 0, 0, &node, NULL, NULL, NULL);
  if (r < 0) return -r;
  node->atime_ms = atime_s * 1000.0;
  node->mtime_ms = mtime_s * 1000.0;
  node->ctime_ms = fsh_sim_fs_now_ms();
  return 0;
}

static int fsh_sim_fs_mkdtemp_c(const char *prefix, char **out) {
  fsh_sim_fs_ensure();
  static const char alpha[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
  size_t plen = strlen(prefix);
  char *buf = fsh_xmalloc(plen + 7);
  memcpy(buf, prefix, plen);
  buf[plen + 6] = '\0';
  for (int tries = 0; tries < 256; tries++) {
    for (int i = 0; i < 6; i++) {
      buf[plen + i] = alpha[fsh_sim_next_u64(fsh_sim_fs_rng) % (sizeof(alpha) - 1)];
    }
    int err = fsh_sim_fs_mkdir_one(buf, 0700);
    if (err == 0) {
      *out = buf;
      return 0;
    }
    if (err != EEXIST) {
      free(buf);
      return err;
    }
  }
  free(buf);
  return EEXIST;
}

static int fsh_sim_fs_copy_file_c(const char *from, const char *to, int64_t mode) {
  int64_t in = fsh_sim_fs_open(from, O_RDONLY, 0);
  if (in < 0) return (int)(-in);
  int64_t src_out[8];
  double src_times[4];
  int64_t sr = fsh_sim_fs_fd_stat(in, src_out, src_times);
  if (sr < 0) {
    fsh_sim_fs_fd_call(3, in, 0);
    return (int)(-sr);
  }
  int created = 0;
  int64_t out = fsh_sim_fs_open(to, O_WRONLY | O_CREAT | O_EXCL, src_out[1] & 07777);
  if (out >= 0) {
    created = 1;
  } else if (!(mode & 1) && out == -EEXIST) {
    out = fsh_sim_fs_open(to, O_WRONLY | O_CREAT, src_out[1] & 07777);
  }
  if (out < 0) {
    fsh_sim_fs_fd_call(3, in, 0);
    return (int)(-out);
  }
  int failure = 0;
  if (!created) {
    int64_t dst_out[8];
    double dst_times[4];
    int64_t dr = fsh_sim_fs_fd_stat(out, dst_out, dst_times);
    if (dr < 0) failure = (int)(-dr);
    else if (src_out[4] == dst_out[4] && src_out[5] == dst_out[5]) {
      fsh_sim_fs_fd_call(3, in, 0);
      fsh_sim_fs_fd_call(3, out, 0);
      return 0;
    } else {
      int64_t tr = fsh_sim_fs_fd_call(0, out, 0);
      if (tr < 0) failure = (int)(-tr);
    }
  }
  if (!failure && src_out[2] == FSH_SIM_INODE_DIR) {
#ifdef __APPLE__
    failure = ENOTSUP;
#else
    failure = EISDIR;
#endif
  }
  if (!failure) {
    fsh_sim_fs_fd_call(1, out, src_out[1] & 07777);
    uint8_t buf[65536];
    for (int64_t at = 0; !failure && at < src_out[0];) {
      int64_t want = src_out[0] - at < (int64_t)sizeof buf ? src_out[0] - at : (int64_t)sizeof buf;
      int64_t got = fsh_sim_fs_read(in, buf, want, at);
      if (got < 0) {
        failure = (int)(-got);
        break;
      }
      if (got == 0) break;
      for (int64_t put = 0; put < got && !failure;) {
        int64_t n = fsh_sim_fs_write(out, buf + put, got - put, -1);
        if (n < 0) failure = (int)(-n);
        else put += n;
      }
      at += got;
    }
  }
  if (!failure) {
    fsh_sim_fd *of = fsh_sim_fd_get(out);
    if (of && of->inode) {
      of->inode->atime_ms = src_times[1];
      of->inode->mtime_ms = src_times[0];
    }
  }
  fsh_sim_fs_fd_call(3, in, 0);
  fsh_sim_fs_fd_call(3, out, 0);
  if (failure && created) fsh_sim_fs_unlink_c(to);
  return failure;
}

static int fsh_sim_fs_mksock_c(const char *path, uint32_t mode, int64_t *out_ino) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return -EIO;
  fsh_sim_inode *node = NULL;
  fsh_sim_inode *parent = NULL;
  char *leaf = NULL;
  int trailing = 0;
  int r = fsh_sim_fs_resolve(path, 0, 1, &node, &parent, &leaf, &trailing);
  if (r < 0) return r;
  if (node != NULL) {
    free(leaf);
    return -EADDRINUSE;
  }
  if (trailing || !leaf || strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) {
    free(leaf);
    return -EADDRINUSE;
  }
  if (fsh_sim_fs_disk_full) {
    free(leaf);
    return -ENOSPC;
  }
  fsh_sim_inode *sock = fsh_sim_inode_new(FSH_SIM_INODE_SOCK, mode & 0777 & ~0022);
  fsh_sim_dir_add(parent, leaf, sock);
  free(leaf);
  if (out_ino) *out_ino = sock->ino;
  return 0;
}

static int fsh_sim_fs_sock_ino_c(const char *path, int64_t *out_ino) {
  fsh_sim_fs_ensure();
  if (fsh_sim_fs_should_io_error()) return -EIO;
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, 1, 0, &node, NULL, NULL, NULL);
  if (r < 0) return r;
  if (node->kind != FSH_SIM_INODE_SOCK) return -ECONNREFUSED;
  if (out_ino) *out_ino = node->ino;
  return 0;
}

static int fsh_sim_fs_lstat_sock_ino_c(const char *path, int64_t *out_dev, int64_t *out_ino) {
  fsh_sim_fs_ensure();
  fsh_sim_inode *node = NULL;
  int r = fsh_sim_fs_resolve(path, 0, 0, &node, NULL, NULL, NULL);
  if (r < 0 || !node || node->kind != FSH_SIM_INODE_SOCK) return 0;
  if (out_dev) *out_dev = 1;
  if (out_ino) *out_ino = node->ino;
  return 1;
}

// Public C entry points for std:sim filesystem fault injection.
void fsh_rt_sim_fs_set_faults(
  int32_t disk_full,
  int64_t disk_limit,
  double io_error_rate,
  double partial_write_rate,
  int64_t slow_fsync_min_ms,
  int64_t slow_fsync_max_ms
) {
  fsh_sim_init();
  if (!FSH_VIRTUAL) return;
  fsh_sim_fs_ensure();
  if (disk_full >= 0) fsh_sim_fs_disk_full = disk_full ? 1 : 0;
  if (disk_limit >= -1) fsh_sim_fs_disk_limit = disk_limit;
  if (!isnan(io_error_rate) && io_error_rate >= 0.0) {
    fsh_sim_fs_io_error_rate = io_error_rate > 1.0 ? 1.0 : io_error_rate;
  }
  if (!isnan(partial_write_rate) && partial_write_rate >= 0.0) {
    fsh_sim_fs_partial_write_rate = partial_write_rate > 1.0 ? 1.0 : partial_write_rate;
  }
  if (slow_fsync_min_ms >= 0) {
    fsh_sim_fs_slow_fsync_min_ms = slow_fsync_min_ms;
    if (slow_fsync_max_ms < 0) fsh_sim_fs_slow_fsync_max_ms = slow_fsync_min_ms;
  }
  if (slow_fsync_max_ms >= 0) {
    fsh_sim_fs_slow_fsync_max_ms = slow_fsync_max_ms < fsh_sim_fs_slow_fsync_min_ms
      ? fsh_sim_fs_slow_fsync_min_ms : slow_fsync_max_ms;
  }
}

void fsh_rt_sim_fs_reset_faults(void) {
  fsh_sim_init();
  if (!FSH_VIRTUAL) return;
  fsh_sim_fs_disk_full = 0;
  fsh_sim_fs_disk_limit = -1;
  fsh_sim_fs_io_error_rate = 0.0;
  fsh_sim_fs_partial_write_rate = 0.0;
  fsh_sim_fs_slow_fsync_min_ms = 0;
  fsh_sim_fs_slow_fsync_max_ms = 0;
}

void fsh_rt_sim_fs_reset(void) {
  fsh_sim_init();
  if (!FSH_VIRTUAL) return;
  fsh_sim_fs_free();
  fsh_sim_fs_ensure();
}
