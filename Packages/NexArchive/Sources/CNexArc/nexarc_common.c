/* nexarc: shared code (path safety, output files, limits, split/join, dispatch). */
#if !defined(__APPLE__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#include "nexarc_private.h"

#include <errno.h>
#include <fcntl.h>
#include <iconv.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

void nx_msg(char *message, size_t size, const char *fmt, ...) {
    if (!message || size == 0) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(message, size, fmt, ap);
    va_end(ap);
}

const char *nexarc_status_text(nexarc_status s) {
    switch (s) {
    case NEXARC_OK: return "Done";
    case NEXARC_ERROR: return "Something went wrong";
    case NEXARC_NEED_PASSWORD: return "This archive needs a password";
    case NEXARC_BAD_PASSWORD: return "Wrong password";
    case NEXARC_CANCELLED: return "Cancelled";
    case NEXARC_UNSUPPORTED: return "Not an archive NexUtility can open";
    case NEXARC_DAMAGED: return "The archive is damaged";
    case NEXARC_MISSING_VOLUME: return "A part of the archive is missing";
    case NEXARC_LIMIT: return "Stopped: the archive expands to more than the safety limit";
    case NEXARC_IO: return "Could not read or write a file";
    case NEXARC_PARTIAL: return "Finished with problems";
    }
    return "Unknown";
}

/* ---- locale ---- */

void nx_locale_enter(nx_locale *l) {
    static const char *names[] = { "C.UTF-8", "en_US.UTF-8", "UTF-8", NULL };
    l->loc = (locale_t)0;
    l->old = (locale_t)0;
    for (int i = 0; names[i] && !l->loc; i++) l->loc = newlocale(LC_CTYPE_MASK, names[i], (locale_t)0);
    if (l->loc) l->old = uselocale(l->loc);
}

void nx_locale_leave(nx_locale *l) {
    if (l->loc) {
        uselocale(l->old ? l->old : LC_GLOBAL_LOCALE);
        freelocale(l->loc);
        l->loc = (locale_t)0;
    }
}

/* ---- names ---- */

int nx_is_valid_utf8(const char *s) {
    const unsigned char *p = (const unsigned char *)s;
    while (*p) {
        unsigned c = *p;
        int n;
        if (c < 0x80) { p++; continue; }
        else if ((c & 0xE0) == 0xC0) { n = 1; if (c < 0xC2) return 0; }
        else if ((c & 0xF0) == 0xE0) n = 2;
        else if ((c & 0xF8) == 0xF0) { n = 3; if (c > 0xF4) return 0; }
        else return 0;
        for (int i = 1; i <= n; i++) if ((p[i] & 0xC0) != 0x80) return 0;
        p += n + 1;
    }
    return 1;
}

static char *nx_iconv(const char *raw, const char *from) {
    iconv_t cd = iconv_open("UTF-8", from);
    if (cd == (iconv_t)-1) return NULL;
    size_t inleft = strlen(raw);
    size_t cap = inleft * 4 + 4, outleft = cap - 1;
    char *out = malloc(cap);
    if (!out) { iconv_close(cd); return NULL; }
    char *in = (char *)raw, *o = out;
    size_t r = iconv(cd, &in, &inleft, &o, &outleft);
    iconv_close(cd);
    if (r == (size_t)-1) { free(out); return NULL; }
    *o = 0;
    return out;
}

/* Last resort: Latin-1 bytes to UTF-8 (cannot fail). */
static char *nx_latin1(const char *raw) {
    size_t n = strlen(raw);
    char *out = malloc(n * 2 + 1), *o = out;
    if (!out) return NULL;
    for (const unsigned char *p = (const unsigned char *)raw; *p; p++) {
        if (*p < 0x80) *o++ = (char)*p;
        else { *o++ = (char)(0xC0 | (*p >> 6)); *o++ = (char)(0x80 | (*p & 0x3F)); }
    }
    *o = 0;
    return out;
}

char *nx_to_utf8(const char *raw, const char *charset, const char *fallback_charset) {
    if (!raw) return strdup("");
    if (charset && *charset) {
        char *r = nx_iconv(raw, charset);
        if (r) return r;
    }
    if (nx_is_valid_utf8(raw)) return strdup(raw);
    if (fallback_charset) {
        char *r = nx_iconv(raw, fallback_charset);
        if (r) return r;
    }
    return nx_latin1(raw);
}

uint64_t nx_file_size(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 ? (uint64_t)st.st_size : 0;
}

uint64_t nx_volumes_size(const char *const *volumes, int32_t count) {
    uint64_t t = 0;
    for (int32_t i = 0; i < count; i++) t += nx_file_size(volumes[i]);
    return t;
}

/* ---- path safety ---- */

int nexarc_safe_relative_path(const char *path, char *out, size_t out_size) {
    if (!out || out_size == 0) return 0;
    out[0] = 0;
    if (!path) return 0;
    size_t len = strlen(path);
    char *tmp = malloc(len + 1);
    if (!tmp) return 0;
    for (size_t i = 0; i <= len; i++) tmp[i] = path[i] == '\\' ? '/' : path[i];
    char *p = tmp;
    /* drive letter "C:" */
    if (((p[0] >= 'A' && p[0] <= 'Z') || (p[0] >= 'a' && p[0] <= 'z')) && p[1] == ':') p += 2;
    size_t used = 0;
    int ok = 1;
    char *save = NULL;
    for (char *comp = strtok_r(p, "/", &save); comp; comp = strtok_r(NULL, "/", &save)) {
        if (strcmp(comp, ".") == 0 || comp[0] == 0) continue;
        if (strcmp(comp, "..") == 0) { ok = 0; break; }
        /* strip control characters inside a component */
        char clean[1024];
        size_t c = 0;
        for (char *q = comp; *q && c < sizeof(clean) - 1; q++) {
            unsigned char ch = (unsigned char)*q;
            if (ch < 0x20 || ch == 0x7F) continue;
            clean[c++] = (ch == ':') ? '_' : (char)ch;
        }
        clean[c] = 0;
        if (c == 0 || strcmp(clean, ".") == 0 || strcmp(clean, "..") == 0) continue;
        size_t need = c + (used ? 1 : 0);
        if (used + need + 1 > out_size) { ok = 0; break; }
        if (used) out[used++] = '/';
        memcpy(out + used, clean, c);
        used += c;
        out[used] = 0;
    }
    free(tmp);
    if (!ok || used == 0) { out[0] = 0; return 0; }
    return 1;
}

/* ---- output ---- */

void nx_out_init(nx_out *o, const char *dest, const nexarc_extract_options *opt, const nexarc_callbacks *cb,
                 uint64_t archive_size, char *message, size_t message_size) {
    memset(o, 0, sizeof(*o));
    o->dest = dest;
    o->opt = opt;
    o->cb = cb;
    o->archive_size = archive_size;
    o->message = message;
    o->message_size = message_size;
}

int nx_selected(const nx_out *o, int32_t index) {
    if (!o->opt || !o->opt->indices) return 1;
    int32_t lo = 0, hi = o->opt->index_count - 1;
    while (lo <= hi) {
        int32_t mid = (lo + hi) / 2, v = o->opt->indices[mid];
        if (v == index) return 1;
        if (v < index) lo = mid + 1; else hi = mid - 1;
    }
    return 0;
}

void nx_report(const nx_out *o, int32_t index, const char *path, nexarc_entry_result r, const char *out_path,
               const char *message) {
    if (o->cb && o->cb->report) o->cb->report(o->cb->ctx, index, path ? path : "", r, out_path, message);
}

int nx_progress(const nexarc_callbacks *cb, uint64_t done, uint64_t total, const char *current) {
    if (cb && cb->progress) return cb->progress(cb->ctx, done, total, current ? current : "");
    return 0;
}

/* Creates every folder of rel (all components when is_dir, else all but the last) under dest.
 * Refuses to pass through symlinks or files. */
static int nx_make_dirs(const char *dest, const char *rel, int include_last) {
    char path[NX_PATH_MAX];
    size_t dlen = strlen(dest);
    if (dlen + strlen(rel) + 2 >= sizeof(path)) return -1;
    memcpy(path, dest, dlen);
    if (dlen == 0 || path[dlen - 1] != '/') path[dlen++] = '/';
    path[dlen] = 0;
    const char *p = rel;
    while (*p) {
        const char *slash = strchr(p, '/');
        if (!slash && !include_last) break;
        size_t n = slash ? (size_t)(slash - p) : strlen(p);
        size_t cur = strlen(path);
        memcpy(path + cur, p, n);
        path[cur + n] = 0;
        struct stat st;
        if (lstat(path, &st) == 0) {
            if (S_ISLNK(st.st_mode) || !S_ISDIR(st.st_mode)) return -1;
        } else if (mkdir(path, 0755) != 0 && errno != EEXIST) {
            return -1;
        }
        if (!slash) break;
        strcat(path, "/");
        p = slash + 1;
    }
    return 0;
}

static int nx_exists(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0;
}

/* "a/b/name.ext" -> "a/b/name 2.ext" ... first free one. */
static void nx_unique(char *full, size_t size) {
    if (!nx_exists(full)) return;
    char base[NX_PATH_MAX], ext[256] = "";
    snprintf(base, sizeof(base), "%s", full);
    char *slash = strrchr(base, '/');
    char *dot = strrchr(base, '.');
    if (dot && (!slash || dot > slash + 1)) {
        snprintf(ext, sizeof(ext), "%s", dot);
        *dot = 0;
    }
    for (int n = 2; n < 100000; n++) {
        snprintf(full, size, "%s %d%s", base, n, ext);
        if (!nx_exists(full)) return;
    }
}

static int nx_has_dotdot(const char *p) {
    for (const char *s = p; (s = strstr(s, "..")) != NULL; s += 2) {
        int start = s == p || s[-1] == '/' || s[-1] == '\\';
        int end = s[2] == 0 || s[2] == '/' || s[2] == '\\';
        if (start && end) return 1;
    }
    return 0;
}

nexarc_entry_result nx_prepare(nx_out *o, const char *entry_path, int is_dir, char *full, size_t full_size,
                               char *rel, size_t rel_size, const char **why) {
    *why = NULL;
    const char *p = entry_path;
    const char *strip = o->opt ? o->opt->strip_prefix : NULL;
    if (strip && *strip) {
        size_t sl = strlen(strip);
        if (strncmp(p, strip, sl) == 0 && (p[sl] == '/' || p[sl] == 0)) p += sl;
    }
    char safe[NX_PATH_MAX];
    if (!nexarc_safe_relative_path(p, safe, sizeof(safe))) {
        /* the root folder (".", "/", the stripped prefix itself), or a path that escapes */
        if (is_dir && !nx_has_dotdot(p)) { *why = "folder"; return NEXARC_ENTRY_SKIPPED_EXISTS; }
        *why = "Blocked: the path points outside the destination";
        return NEXARC_ENTRY_BLOCKED_PATH;
    }
    if (o->opt && o->opt->flatten) {
        if (is_dir) { *why = "folder"; return NEXARC_ENTRY_SKIPPED_EXISTS; }
        char *last = strrchr(safe, '/');
        if (last) memmove(safe, last + 1, strlen(last + 1) + 1);
    }
    snprintf(rel, rel_size, "%s", safe);
    if (!o->dest) { snprintf(full, full_size, "%s", safe); return NEXARC_ENTRY_OK; }
    if ((size_t)snprintf(full, full_size, "%s/%s", o->dest, safe) >= full_size) {
        *why = "The path is too long";
        return NEXARC_ENTRY_FAILED;
    }
    if (nx_make_dirs(o->dest, safe, is_dir) != 0) {
        *why = "Blocked: a folder on the way is a link or a file";
        return NEXARC_ENTRY_BLOCKED_PATH;
    }
    if (is_dir) return NEXARC_ENTRY_OK;
    struct stat st;
    if (lstat(full, &st) == 0) {
        nexarc_existing rule = o->opt ? o->opt->existing : NEXARC_EXISTING_SKIP;
        if (S_ISDIR(st.st_mode) && rule == NEXARC_EXISTING_REPLACE) rule = NEXARC_EXISTING_KEEP_BOTH;
        if (rule == NEXARC_EXISTING_SKIP) { *why = "A file with this name already exists"; return NEXARC_ENTRY_SKIPPED_EXISTS; }
        if (rule == NEXARC_EXISTING_KEEP_BOTH) nx_unique(full, full_size);
    }
    return NEXARC_ENTRY_OK;
}

int nx_file_open(nx_file *f, const char *final_path) {
    snprintf(f->final_path, sizeof(f->final_path), "%s", final_path);
    char dir[NX_PATH_MAX];
    snprintf(dir, sizeof(dir), "%s", final_path);
    char *slash = strrchr(dir, '/');
    if (slash) *slash = 0; else snprintf(dir, sizeof(dir), ".");
    for (int i = 0; i < 100; i++) {
        snprintf(f->tmp, sizeof(f->tmp), "%s/.nexpart-%08x", dir, (unsigned)arc4random());
        f->fd = open(f->tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
        if (f->fd >= 0) return 0;
        if (errno != EEXIST) break;
    }
    f->fd = -1;
    return -1;
}

static int nx_limit_check(nx_out *o) {
    const nexarc_extract_options *opt = o->opt;
    if (!opt) return 0;
    if (opt->max_total_bytes && o->written > opt->max_total_bytes) { o->limit_hit = 1; return -2; }
    if (opt->max_ratio && o->archive_size && o->written > (64ull << 20) &&
        o->written / o->archive_size > opt->max_ratio) { o->limit_hit = 1; return -2; }
    return 0;
}

int nx_count(nx_out *o, size_t len) {
    o->written += len;
    return nx_limit_check(o);
}

int nx_file_write(nx_out *o, nx_file *f, const void *buf, size_t len) {
    const char *p = buf;
    size_t left = len;
    while (left) {
        ssize_t w = write(f->fd, p, left);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        p += w;
        left -= (size_t)w;
    }
    return nx_count(o, len);
}

int nx_file_commit(nx_out *o, nx_file *f, int64_t mtime) {
    if (mtime > 0 && (!o->opt || o->opt->keep_dates)) {
        struct timespec ts[2];
        ts[0].tv_sec = mtime; ts[0].tv_nsec = 0;
        ts[1] = ts[0];
        futimens(f->fd, ts);
    }
    if (close(f->fd) != 0) { f->fd = -1; unlink(f->tmp); return -1; }
    f->fd = -1;
    /* keep-both was resolved in nx_prepare; if something appeared meanwhile, keep both again */
    if (o->opt && o->opt->existing != NEXARC_EXISTING_REPLACE && nx_exists(f->final_path))
        nx_unique(f->final_path, sizeof(f->final_path));
    if (rename(f->tmp, f->final_path) != 0) { unlink(f->tmp); return -1; }
    return 0;
}

void nx_file_abort(nx_file *f) {
    if (f->fd >= 0) close(f->fd);
    f->fd = -1;
    unlink(f->tmp);
}

int nx_copy_file(nx_out *o, const char *from, nx_file *to) {
    int in = open(from, O_RDONLY | O_NOFOLLOW);
    if (in < 0) return -1;
    char *buf = malloc(NX_BUF_SIZE);
    int rc = buf ? 0 : -1;
    while (rc == 0) {
        ssize_t r = read(in, buf, NX_BUF_SIZE);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) { if (r < 0) rc = -1; break; }
        rc = nx_file_write(o, to, buf, (size_t)r);
    }
    free(buf);
    close(in);
    return rc;
}

void nx_defer_link(nx_out *o, int32_t index, const char *entry_path, const char *rel, const char *target) {
    nx_link *l = calloc(1, sizeof(*l));
    if (!l) return;
    l->rel = strdup(rel);
    l->target = strdup(target ? target : "");
    l->entry_path = strdup(entry_path ? entry_path : rel);
    l->index = index;
    l->next = o->links;
    o->links = l;
}

/* True when target, relative to the folder of rel, stays inside the root. */
static int nx_link_stays_inside(const char *rel, const char *target) {
    if (!target[0] || target[0] == '/' || strchr(target, '\\')) return 0;
    int depth = 0;
    for (const char *p = rel; *p; p++) if (*p == '/') depth++;
    char *t = strdup(target), *save = NULL;
    if (!t) return 0;
    int ok = 1;
    for (char *c = strtok_r(t, "/", &save); c; c = strtok_r(NULL, "/", &save)) {
        if (strcmp(c, ".") == 0 || !c[0]) continue;
        if (strcmp(c, "..") == 0) { if (--depth < 0) { ok = 0; break; } }
        else depth++;
    }
    free(t);
    return ok;
}

void nx_finish_links(nx_out *o) {
    /* reverse to archive order */
    nx_link *rev = NULL;
    while (o->links) { nx_link *n = o->links->next; o->links->next = rev; rev = o->links; o->links = n; }
    for (nx_link *l = rev; l;) {
        nx_link *next = l->next;
        char full[NX_PATH_MAX];
        if (!nx_link_stays_inside(l->rel, l->target)) {
            nx_report(o, l->index, l->entry_path, NEXARC_ENTRY_BLOCKED_PATH, NULL, "Blocked: the link points outside the destination");
            o->failures++;
        } else if (snprintf(full, sizeof(full), "%s/%s", o->dest, l->rel) < (int)sizeof(full) &&
                   nx_make_dirs(o->dest, l->rel, 0) == 0) {
            if (nx_exists(full)) {
                if (o->opt->existing == NEXARC_EXISTING_REPLACE) unlink(full);
                else if (o->opt->existing == NEXARC_EXISTING_KEEP_BOTH) nx_unique(full, sizeof(full));
            }
            if (!nx_exists(full) && symlink(l->target, full) == 0) {
                nx_report(o, l->index, l->entry_path, NEXARC_ENTRY_OK, full, NULL);
            } else {
                nx_report(o, l->index, l->entry_path, NEXARC_ENTRY_SKIPPED_EXISTS, NULL, "A file with this name already exists");
            }
        } else {
            nx_report(o, l->index, l->entry_path, NEXARC_ENTRY_BLOCKED_PATH, NULL, "Blocked: a folder on the way is a link or a file");
            o->failures++;
        }
        free(l->rel); free(l->target); free(l->entry_path); free(l);
        l = next;
    }
}

/* ---- detection and dispatch ---- */

static int nx_has_suffix(const char *s, const char *suffix) {
    size_t a = strlen(s), b = strlen(suffix);
    if (b > a) return 0;
    return strcasecmp(s + a - b, suffix) == 0;
}

nexarc_engine nexarc_detect(const char *path) {
    unsigned char h[8] = {0};
    FILE *f = fopen(path, "rb");
    if (!f) return NEXARC_ENGINE_LIBARCHIVE;
    size_t n = fread(h, 1, sizeof(h), f);
    fclose(f);
    if (n >= 6 && h[0] == '7' && h[1] == 'z' && h[2] == 0xBC && h[3] == 0xAF && h[4] == 0x27 && h[5] == 0x1C)
        return NEXARC_ENGINE_7Z;
    if (n >= 6 && memcmp(h, "Rar!\x1A\x07", 6) == 0) return NEXARC_ENGINE_RAR;
    /* old RAR 1.4 marker */
    if (n >= 4 && memcmp(h, "RE~^", 4) == 0) return NEXARC_ENGINE_RAR;
    (void)nx_has_suffix;
    return NEXARC_ENGINE_LIBARCHIVE;
}

static nexarc_engine nx_engine(const char *const *volumes, int32_t count, const nexarc_open_options *open) {
    if (open && open->engine != NEXARC_ENGINE_AUTO) return open->engine;
    return count > 0 ? nexarc_detect(volumes[0]) : NEXARC_ENGINE_LIBARCHIVE;
}

nexarc_status nexarc_list(const char *const *volumes, int32_t volume_count, const nexarc_open_options *open,
                          const nexarc_callbacks *cb, char *message, size_t message_size) {
    if (message && message_size) message[0] = 0;
    if (volume_count < 1) { nx_msg(message, message_size, "No file"); return NEXARC_ERROR; }
    nx_locale loc;
    nx_locale_enter(&loc);
    nexarc_status s;
    switch (nx_engine(volumes, volume_count, open)) {
    case NEXARC_ENGINE_7Z: s = nx_7z_list(volumes, volume_count, open, cb, message, message_size); break;
    case NEXARC_ENGINE_RAR: s = nx_rar_list(volumes, volume_count, open, cb, message, message_size); break;
    default: s = nx_la_list(volumes, volume_count, open, cb, message, message_size); break;
    }
    nx_locale_leave(&loc);
    if (s != NEXARC_OK && message && message_size && !message[0]) nx_msg(message, message_size, "%s", nexarc_status_text(s));
    return s;
}

nexarc_status nexarc_extract(const char *const *volumes, int32_t volume_count, const nexarc_open_options *open,
                             const char *dest_dir, const nexarc_extract_options *options,
                             const nexarc_callbacks *cb, char *message, size_t message_size) {
    if (message && message_size) message[0] = 0;
    if (volume_count < 1) { nx_msg(message, message_size, "No file"); return NEXARC_ERROR; }
    nexarc_extract_options defaults;
    if (!options) { memset(&defaults, 0, sizeof(defaults)); defaults.keep_dates = 1; options = &defaults; }
    nx_out o;
    nx_out_init(&o, dest_dir, options, cb, nx_volumes_size(volumes, volume_count), message, message_size);
    nx_locale loc;
    nx_locale_enter(&loc);
    nexarc_status s;
    switch (nx_engine(volumes, volume_count, open)) {
    case NEXARC_ENGINE_7Z: s = nx_7z_extract(volumes, volume_count, open, &o); break;
    case NEXARC_ENGINE_RAR: s = nx_rar_extract(volumes, volume_count, open, &o); break;
    default: s = nx_la_extract(volumes, volume_count, open, &o); break;
    }
    if (o.dest && o.links) {
        if (s == NEXARC_OK || s == NEXARC_PARTIAL || s == NEXARC_DAMAGED) nx_finish_links(&o);
        else {
            while (o.links) { nx_link *n = o.links->next; free(o.links->rel); free(o.links->target); free(o.links->entry_path); free(o.links); o.links = n; }
        }
    }
    nx_locale_leave(&loc);
    if (o.limit_hit) s = NEXARC_LIMIT;
    if (s == NEXARC_OK && o.failures > 0) s = NEXARC_PARTIAL;
    if (s != NEXARC_OK && message && message_size && !message[0]) nx_msg(message, message_size, "%s", nexarc_status_text(s));
    return s;
}

nexarc_status nexarc_create(const char *output, const nexarc_item *items, int32_t item_count,
                            const nexarc_create_options *options, const nexarc_callbacks *cb,
                            char *message, size_t message_size) {
    if (message && message_size) message[0] = 0;
    if (!options || item_count < 1) { nx_msg(message, message_size, "Nothing to add"); return NEXARC_ERROR; }
    nx_locale loc;
    nx_locale_enter(&loc);
    nexarc_status s = options->format == NEXARC_FORMAT_7Z
        ? nx_7z_create(output, items, item_count, options, cb, message, message_size)
        : nx_la_create(output, items, item_count, options, cb, message, message_size);
    nx_locale_leave(&loc);
    if (s != NEXARC_OK && message && message_size && !message[0]) nx_msg(message, message_size, "%s", nexarc_status_text(s));
    return s;
}

/* ---- split / join ---- */

nexarc_status nexarc_split(const char *file, const char *out_dir, uint64_t part_size, int32_t *parts_out,
                           const nexarc_callbacks *cb, char *message, size_t message_size) {
    if (parts_out) *parts_out = 0;
    if (part_size < 1024) { nx_msg(message, message_size, "Part size must be at least 1 KB"); return NEXARC_ERROR; }
    int in = open(file, O_RDONLY);
    if (in < 0) { nx_msg(message, message_size, "Could not open %s", file); return NEXARC_IO; }
    uint64_t total = nx_file_size(file), done = 0;
    const char *name = strrchr(file, '/');
    name = name ? name + 1 : file;
    char *buf = malloc(NX_BUF_SIZE);
    nexarc_status s = buf ? NEXARC_OK : NEXARC_ERROR;
    int part = 0, out = -1;
    uint64_t in_part = 0;
    while (s == NEXARC_OK) {
        ssize_t r = read(in, buf, NX_BUF_SIZE);
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) { s = NEXARC_IO; break; }
        if (r == 0) break;
        size_t off = 0;
        while (off < (size_t)r && s == NEXARC_OK) {
            if (out < 0) {
                char path[NX_PATH_MAX];
                part++;
                snprintf(path, sizeof(path), "%s/%s.%03d", out_dir, name, part);
                out = open(path, O_WRONLY | O_CREAT | O_EXCL, 0644);
                if (out < 0) { nx_msg(message, message_size, "Could not create %s.%03d (does it already exist?)", name, part); s = NEXARC_IO; break; }
                in_part = 0;
            }
            size_t chunk = (size_t)r - off;
            if (chunk > part_size - in_part) chunk = (size_t)(part_size - in_part);
            const char *p = buf + off;
            size_t left = chunk;
            while (left) {
                ssize_t w = write(out, p, left);
                if (w < 0) { if (errno == EINTR) continue; s = NEXARC_IO; break; }
                p += w; left -= (size_t)w;
            }
            off += chunk; in_part += chunk; done += chunk;
            if (in_part == part_size) { close(out); out = -1; }
        }
        if (nx_progress(cb, done, total, name)) s = NEXARC_CANCELLED;
    }
    if (out >= 0) close(out);
    free(buf);
    close(in);
    if (s != NEXARC_OK) {
        for (int i = 1; i <= part; i++) {
            char path[NX_PATH_MAX];
            snprintf(path, sizeof(path), "%s/%s.%03d", out_dir, name, i);
            unlink(path);
        }
        part = 0;
    }
    if (parts_out) *parts_out = part;
    return s;
}

nexarc_status nexarc_join(const char *const *parts, int32_t part_count, const char *output,
                          const nexarc_callbacks *cb, char *message, size_t message_size) {
    for (int32_t i = 0; i < part_count; i++) {
        if (access(parts[i], R_OK) != 0) { nx_msg(message, message_size, "Missing part: %s", parts[i]); return NEXARC_MISSING_VOLUME; }
    }
    int out = open(output, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (out < 0) { nx_msg(message, message_size, "Could not create the joined file"); return NEXARC_IO; }
    uint64_t total = nx_volumes_size(parts, part_count), done = 0;
    char *buf = malloc(NX_BUF_SIZE);
    nexarc_status s = buf ? NEXARC_OK : NEXARC_ERROR;
    for (int32_t i = 0; i < part_count && s == NEXARC_OK; i++) {
        int in = open(parts[i], O_RDONLY);
        if (in < 0) { s = NEXARC_IO; break; }
        for (;;) {
            ssize_t r = read(in, buf, NX_BUF_SIZE);
            if (r < 0 && errno == EINTR) continue;
            if (r < 0) { s = NEXARC_IO; break; }
            if (r == 0) break;
            const char *p = buf;
            size_t left = (size_t)r;
            while (left) {
                ssize_t w = write(out, p, left);
                if (w < 0) { if (errno == EINTR) continue; s = NEXARC_IO; break; }
                p += w; left -= (size_t)w;
            }
            if (s != NEXARC_OK) break;
            done += (uint64_t)r;
            if (nx_progress(cb, done, total, parts[i])) { s = NEXARC_CANCELLED; break; }
        }
        close(in);
    }
    free(buf);
    if (close(out) != 0 && s == NEXARC_OK) s = NEXARC_IO;
    if (s != NEXARC_OK) unlink(output);
    return s;
}
