/* nexarc: libarchive engine (zip, tar family, single-file compressors, iso, cab, cpio, ar, lha, warc). */
#if !defined(__APPLE__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#include "nexarc_private.h"

#include <archive.h>
#include <archive_entry.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

/* ---------------- zip central directory (compressed sizes and CRCs, which libarchive doesn't expose) ---- */

typedef struct { char *name; uint64_t csize; uint32_t crc; int used; } zip_cd_entry;
typedef struct { zip_cd_entry *v; size_t n; } zip_cd;

static uint16_t rd16(const unsigned char *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const unsigned char *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint64_t rd64(const unsigned char *p) { return (uint64_t)rd32(p) | ((uint64_t)rd32(p + 4) << 32); }

static void zip_cd_free(zip_cd *cd) {
    for (size_t i = 0; i < cd->n; i++) free(cd->v[i].name);
    free(cd->v);
    cd->v = NULL; cd->n = 0;
}

/* Best effort: on any inconsistency it returns an empty list. */
static void zip_cd_read(const char *path, const char *charset, zip_cd *cd) {
    cd->v = NULL; cd->n = 0;
    FILE *f = fopen(path, "rb");
    if (!f) return;
    if (fseeko(f, 0, SEEK_END) != 0) { fclose(f); return; }
    off_t fsize = ftello(f);
    size_t tail = fsize < 65557 ? (size_t)fsize : 65557;
    unsigned char *buf = malloc(tail);
    if (!buf || fseeko(f, fsize - (off_t)tail, SEEK_SET) != 0 || fread(buf, 1, tail, f) != tail) { free(buf); fclose(f); return; }
    long eocd = -1;
    for (long i = (long)tail - 22; i >= 0; i--) if (rd32(buf + i) == 0x06054b50) { eocd = i; break; }
    if (eocd < 0) { free(buf); fclose(f); return; }
    uint64_t count = rd16(buf + eocd + 10), cdsize = rd32(buf + eocd + 12), cdoff = rd32(buf + eocd + 16);
    if (eocd >= 20 && rd32(buf + eocd - 20) == 0x07064b50) {
        uint64_t z64off = rd64(buf + eocd - 20 + 8);
        unsigned char z[56];
        if (fseeko(f, (off_t)z64off, SEEK_SET) == 0 && fread(z, 1, 56, f) == 56 && rd32(z) == 0x06064b50) {
            count = rd64(z + 32); cdsize = rd64(z + 40); cdoff = rd64(z + 48);
        }
    }
    free(buf);
    if (count == 0 || count > 5000000 || cdsize > (512ull << 20) || cdoff + cdsize > (uint64_t)fsize) { fclose(f); return; }
    unsigned char *c = malloc((size_t)cdsize);
    if (!c || fseeko(f, (off_t)cdoff, SEEK_SET) != 0 || fread(c, 1, (size_t)cdsize, f) != cdsize) { free(c); fclose(f); return; }
    fclose(f);
    cd->v = calloc((size_t)count, sizeof(zip_cd_entry));
    if (!cd->v) { free(c); return; }
    size_t p = 0;
    for (uint64_t i = 0; i < count && p + 46 <= cdsize; i++) {
        if (rd32(c + p) != 0x02014b50) break;
        uint16_t flags = rd16(c + p + 8), nlen = rd16(c + p + 28), xlen = rd16(c + p + 30), clen = rd16(c + p + 32);
        uint32_t crc = rd32(c + p + 16);
        uint64_t csize = rd32(c + p + 20), usize = rd32(c + p + 24);
        if (p + 46 + nlen + xlen + clen > cdsize) break;
        /* zip64 extra field */
        size_t x = p + 46 + nlen, xend = x + xlen;
        while (x + 4 <= xend) {
            uint16_t id = rd16(c + x), sz = rd16(c + x + 2);
            if (x + 4 + sz > xend) break;
            if (id == 0x0001) {
                size_t q = x + 4;
                if (usize == 0xFFFFFFFF && q + 8 <= x + 4 + sz) { usize = rd64(c + q); q += 8; }
                if (csize == 0xFFFFFFFF && q + 8 <= x + 4 + sz) { csize = rd64(c + q); }
            }
            x += 4 + sz;
        }
        char *raw = malloc(nlen + 1);
        if (!raw) break;
        memcpy(raw, c + p + 46, nlen);
        raw[nlen] = 0;
        char *name = (flags & 0x800) ? nx_to_utf8(raw, NULL, "CP437") : nx_to_utf8(raw, charset, "CP437");
        free(raw);
        cd->v[cd->n].name = name;
        cd->v[cd->n].csize = csize;
        cd->v[cd->n].crc = crc;
        cd->n++;
        p += 46 + nlen + xlen + clen;
    }
    free(c);
}

static zip_cd_entry *zip_cd_find(zip_cd *cd, const char *name) {
    for (size_t i = 0; i < cd->n; i++) {
        if (cd->v[i].used || !cd->v[i].name) continue;
        const char *a = cd->v[i].name;
        size_t la = strlen(a), lb = strlen(name);
        /* libarchive drops a trailing '/' on folders in some cases */
        if (strcmp(a, name) == 0 || (la == lb + 1 && a[la - 1] == '/' && strncmp(a, name, lb) == 0)) {
            cd->v[i].used = 1;
            return &cd->v[i];
        }
    }
    return NULL;
}

/* ---------------- reading ---------------- */

static const char *base_name(const char *p) {
    const char *s = strrchr(p, '/');
    return s ? s + 1 : p;
}

/* "Photos.tar.gz" stays as is for raw; "notes.txt.gz" -> "notes.txt"; "x.tgz" -> "x.tar" */
static void raw_entry_name(const char *archive_path, char *out, size_t size) {
    snprintf(out, size, "%s", base_name(archive_path));
    static const char *exts[] = { ".gz", ".gzip", ".bz2", ".bzip2", ".xz", ".lzma", ".zst", ".zstd", ".lz4", ".lz", ".z", ".Z", NULL };
    size_t n = strlen(out);
    for (int i = 0; exts[i]; i++) {
        size_t e = strlen(exts[i]);
        if (n > e && strcasecmp(out + n - e, exts[i]) == 0) { out[n - e] = 0; return; }
    }
    if (n > 4 && (strcasecmp(out + n - 4, ".tgz") == 0 || strcasecmp(out + n - 4, ".tbz") == 0 || strcasecmp(out + n - 4, ".txz") == 0)) {
        strcpy(out + n - 4, ".tar");
        return;
    }
    if (strlen(out) + 4 < size) strcat(out, ".out");
}

static struct archive *la_open(const char *const *v, int32_t n, const nexarc_open_options *open, char *msg, size_t msz,
                               nexarc_status *status) {
    struct archive *a = archive_read_new();
    if (!a) { *status = NEXARC_ERROR; return NULL; }
    archive_read_support_filter_all(a);
    archive_read_support_format_all(a);
    archive_read_support_format_raw(a);
    if (open && open->charset && *open->charset) {
        char opt[96];
        snprintf(opt, sizeof(opt), "hdrcharset=%s", open->charset);
        archive_read_set_options(a, opt); /* formats without the option ignore it */
    }
    if (open && open->password && *open->password) archive_read_add_passphrase(a, open->password);
    int r;
    if (n == 1) r = archive_read_open_filename(a, v[0], 128 * 1024);
    else {
        const char **list = calloc((size_t)n + 1, sizeof(char *));
        if (!list) { archive_read_free(a); *status = NEXARC_ERROR; return NULL; }
        for (int32_t i = 0; i < n; i++) list[i] = v[i];
        r = archive_read_open_filenames(a, list, 128 * 1024);
        free(list);
    }
    if (r != ARCHIVE_OK) {
        nx_msg(msg, msz, "%s", archive_error_string(a) ? archive_error_string(a) : "Could not open the file");
        *status = archive_errno(a) == ENOENT || archive_errno(a) == EACCES ? NEXARC_IO : NEXARC_UNSUPPORTED;
        archive_read_free(a);
        return NULL;
    }
    *status = NEXARC_OK;
    return a;
}

static nexarc_status classify_error(struct archive *a, int have_password, char *msg, size_t msz) {
    const char *e = archive_error_string(a);
    if (!e) e = "Unknown error";
    if (strcasestr(e, "passphrase") || strcasestr(e, "password")) {
        if (strcasestr(e, "incorrect") || strcasestr(e, "wrong") || strcasestr(e, "bad")) {
            nx_msg(msg, msz, "Wrong password");
            return NEXARC_BAD_PASSWORD;
        }
        if (have_password) { nx_msg(msg, msz, "Wrong password"); return NEXARC_BAD_PASSWORD; }
        nx_msg(msg, msz, "This archive needs a password");
        return NEXARC_NEED_PASSWORD;
    }
    if (strcasestr(e, "not supported") || strcasestr(e, "unsupported")) {
        nx_msg(msg, msz, "%s", e);
        return NEXARC_UNSUPPORTED;
    }
    nx_msg(msg, msz, "%s", e);
    return NEXARC_DAMAGED;
}

/* Name of an entry as UTF-8 (malloc'd). */
static char *entry_name(struct archive *a, struct archive_entry *e, const char *archive_path,
                        const nexarc_open_options *open) {
    int fmt = archive_format(a) & ARCHIVE_FORMAT_BASE_MASK;
    if (fmt == ARCHIVE_FORMAT_RAW) {
        char n[1024];
        raw_entry_name(archive_path, n, sizeof(n));
        return strdup(n);
    }
    const char *raw = archive_entry_pathname(e);
    if (!raw) raw = archive_entry_pathname_utf8(e);
    if (!raw) return strdup("");
    const char *fallback = fmt == ARCHIVE_FORMAT_ZIP || fmt == ARCHIVE_FORMAT_LHA ? "CP437" : "ISO-8859-1";
    (void)open; /* the override was applied by libarchive (hdrcharset) */
    return nx_to_utf8(raw, NULL, fallback);
}

/* A non-archive file read through "raw" with no decompression is not an archive. */
static int is_plain_file(struct archive *a) {
    return (archive_format(a) & ARCHIVE_FORMAT_BASE_MASK) == ARCHIVE_FORMAT_RAW && archive_filter_count(a) <= 1;
}

nexarc_status nx_la_list(const char *const *v, int32_t n, const nexarc_open_options *open, const nexarc_callbacks *cb,
                         char *msg, size_t msz) {
    nexarc_status st;
    struct archive *a = la_open(v, n, open, msg, msz, &st);
    if (!a) return st;
    int have_pw = open && open->password && *open->password;
    zip_cd cd = { NULL, 0 };
    int cd_loaded = 0;
    struct archive_entry *e;
    int32_t idx = 0;
    int r;
    st = NEXARC_OK;
    while ((r = archive_read_next_header(a, &e)) == ARCHIVE_OK || r == ARCHIVE_WARN) {
        if (idx == 0 && is_plain_file(a)) { nx_msg(msg, msz, "This file is not an archive"); st = NEXARC_UNSUPPORTED; break; }
        if (!cd_loaded) {
            cd_loaded = 1;
            if (n == 1 && (archive_format(a) & ARCHIVE_FORMAT_BASE_MASK) == ARCHIVE_FORMAT_ZIP)
                zip_cd_read(v[0], open ? open->charset : NULL, &cd);
        }
        char *name = entry_name(a, e, v[0], open);
        nexarc_entry ent;
        memset(&ent, 0, sizeof(ent));
        ent.index = idx;
        ent.path = name;
        ent.size = archive_entry_size_is_set(e) ? (uint64_t)archive_entry_size(e) : 0;
        ent.mtime = archive_entry_mtime_is_set(e) ? (int64_t)archive_entry_mtime(e) : 0;
        mode_t type = archive_entry_filetype(e);
        ent.is_dir = type == AE_IFDIR;
        ent.is_symlink = type == AE_IFLNK;
        ent.is_encrypted = archive_entry_is_encrypted(e);
        const char *hl = archive_entry_hardlink(e);
        if (ent.is_symlink) ent.link_target = archive_entry_symlink(e);
        else if (hl) { ent.link_target = hl; ent.is_hardlink = 1; }
        zip_cd_entry *z = cd.n ? zip_cd_find(&cd, name) : NULL;
        if (z) { ent.packed = z->csize; ent.crc = z->crc; ent.has_crc = !ent.is_dir; }
        int stop = cb && cb->entry ? cb->entry(cb->ctx, &ent) : 0;
        free(name);
        idx++;
        if (stop) { st = NEXARC_CANCELLED; break; }
        /* Encrypted headers can't be skipped without a password in some formats; skipping is cheap otherwise. */
        if (archive_read_data_skip(a) == ARCHIVE_FATAL) { st = classify_error(a, have_pw, msg, msz); break; }
    }
    if (st == NEXARC_OK && r == ARCHIVE_FATAL) {
        st = classify_error(a, have_pw, msg, msz);
        if (idx == 0 && st == NEXARC_DAMAGED) st = NEXARC_UNSUPPORTED;
    }
    if (st == NEXARC_OK && idx == 0 && r == ARCHIVE_EOF && archive_format(a) == 0) {
        nx_msg(msg, msz, "This file is not an archive");
        st = NEXARC_UNSUPPORTED;
    }
    zip_cd_free(&cd);
    archive_read_free(a);
    return st;
}

typedef struct hl_map { char *entry; char *out; struct hl_map *next; } hl_map;

nexarc_status nx_la_extract(const char *const *v, int32_t n, const nexarc_open_options *open, nx_out *o) {
    nexarc_status st;
    struct archive *a = la_open(v, n, open, o->message, o->message_size, &st);
    if (!a) return st;
    int have_pw = open && open->password && *open->password;
    char *buf = malloc(NX_BUF_SIZE);
    if (!buf) { archive_read_free(a); return NEXARC_ERROR; }
    hl_map *written = NULL; /* entry path -> output file, for hard links */
    struct archive_entry *e;
    int32_t idx = -1;
    int r;
    st = NEXARC_OK;
    uint64_t total = o->archive_size;
    while (st == NEXARC_OK && ((r = archive_read_next_header(a, &e)) == ARCHIVE_OK || r == ARCHIVE_WARN)) {
        idx++;
        if (idx == 0 && is_plain_file(a)) { nx_msg(o->message, o->message_size, "This file is not an archive"); st = NEXARC_UNSUPPORTED; break; }
        if (!nx_selected(o, idx)) {
            if (archive_read_data_skip(a) == ARCHIVE_FATAL) st = classify_error(a, have_pw, o->message, o->message_size);
            continue;
        }
        char *name = entry_name(a, e, v[0], open);
        if (nx_progress(o->cb, (uint64_t)archive_filter_bytes(a, -1), total, name)) { free(name); st = NEXARC_CANCELLED; break; }
        mode_t type = archive_entry_filetype(e);
        const char *hl = archive_entry_hardlink(e);
        char full[NX_PATH_MAX], rel[NX_PATH_MAX];
        const char *why = NULL;

        if (type == AE_IFDIR) {
            if (o->dest) {
                nexarc_entry_result res = nx_prepare(o, name, 1, full, sizeof(full), rel, sizeof(rel), &why);
                if (res == NEXARC_ENTRY_BLOCKED_PATH || res == NEXARC_ENTRY_FAILED) { nx_report(o, idx, name, res, NULL, why); o->failures++; }
                else if (res == NEXARC_ENTRY_OK) nx_report(o, idx, name, NEXARC_ENTRY_OK, full, NULL);
            } else nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
            free(name);
            continue;
        }
        if (type == AE_IFLNK) {
            if (!o->dest) nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
            else if (!o->opt->keep_symlinks) nx_report(o, idx, name, NEXARC_ENTRY_SKIPPED_LINK, NULL, "Link skipped");
            else {
                char safe[NX_PATH_MAX];
                if (nexarc_safe_relative_path(name, safe, sizeof(safe)) && !o->opt->flatten) {
                    const char *strip = o->opt->strip_prefix;
                    const char *relp = safe;
                    if (strip && *strip) { size_t sl = strlen(strip); if (strncmp(safe, strip, sl) == 0 && safe[sl] == '/') relp = safe + sl + 1; }
                    nx_defer_link(o, idx, name, relp, archive_entry_symlink(e));
                } else nx_report(o, idx, name, NEXARC_ENTRY_SKIPPED_LINK, NULL, "Link skipped");
            }
            free(name);
            continue;
        }
        if (type != AE_IFREG && !(hl && type == 0)) {
            nx_report(o, idx, name, NEXARC_ENTRY_SKIPPED_LINK, NULL, "Special file skipped");
            free(name);
            continue;
        }
        if (archive_entry_is_data_encrypted(e) && !have_pw) {
            nx_msg(o->message, o->message_size, "This archive needs a password");
            free(name);
            st = NEXARC_NEED_PASSWORD;
            break;
        }
        int64_t mtime = archive_entry_mtime_is_set(e) ? (int64_t)archive_entry_mtime(e) : 0;

        if (!o->dest) { /* test */
            int entry_bad = 0;
            for (;;) {
                la_ssize_t got = archive_read_data(a, buf, NX_BUF_SIZE);
                if (got == 0) break;
                if (got < 0) { entry_bad = 1; break; }
                if (nx_count(o, (size_t)got)) { st = NEXARC_LIMIT; break; }
                if (nx_progress(o->cb, (uint64_t)archive_filter_bytes(a, -1), total, name)) { st = NEXARC_CANCELLED; break; }
            }
            if (entry_bad) {
                nexarc_status c = classify_error(a, have_pw, o->message, o->message_size);
                if (c == NEXARC_NEED_PASSWORD || c == NEXARC_BAD_PASSWORD || c == NEXARC_UNSUPPORTED) st = c;
                else { nx_report(o, idx, name, NEXARC_ENTRY_DAMAGED, NULL, archive_error_string(a)); o->failures++; }
            } else if (st == NEXARC_OK) nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
            free(name);
            continue;
        }

        nexarc_entry_result res = nx_prepare(o, name, 0, full, sizeof(full), rel, sizeof(rel), &why);
        if (res != NEXARC_ENTRY_OK) {
            nx_report(o, idx, name, res, NULL, why);
            if (res != NEXARC_ENTRY_SKIPPED_EXISTS) o->failures++;
            free(name);
            continue;
        }
        nx_file f;
        if (nx_file_open(&f, full) != 0) {
            nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, strerror(errno));
            o->failures++;
            free(name);
            continue;
        }
        int wr = 0, entry_bad = 0;
        if (hl && archive_entry_size(e) == 0) {
            /* hard link to an earlier entry: copy that file */
            const char *src = NULL;
            char *target = nx_to_utf8(hl, NULL, "ISO-8859-1");
            for (hl_map *m = written; m; m = m->next) if (strcmp(m->entry, target) == 0) { src = m->out; break; }
            free(target);
            if (!src || nx_copy_file(o, src, &f) != 0) { nx_file_abort(&f); nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, "The linked file is missing"); o->failures++; free(name); continue; }
        } else {
            uint64_t since = 0;
            for (;;) {
                la_ssize_t got = archive_read_data(a, buf, NX_BUF_SIZE);
                if (got == 0) break;
                if (got < 0) { entry_bad = 1; break; }
                wr = nx_file_write(o, &f, buf, (size_t)got);
                if (wr == -2) { st = NEXARC_LIMIT; break; }
                if (wr == -1) break;
                since += (uint64_t)got;
                if (since >= (4u << 20)) {
                    since = 0;
                    if (nx_progress(o->cb, (uint64_t)archive_filter_bytes(a, -1), total, name)) { st = NEXARC_CANCELLED; break; }
                }
            }
        }
        if (entry_bad) {
            nx_file_abort(&f);
            nexarc_status c = classify_error(a, have_pw, o->message, o->message_size);
            if (c == NEXARC_NEED_PASSWORD || c == NEXARC_BAD_PASSWORD || c == NEXARC_UNSUPPORTED) st = c;
            else { nx_report(o, idx, name, NEXARC_ENTRY_DAMAGED, NULL, archive_error_string(a)); o->failures++; }
        } else if (wr == -1) {
            nx_file_abort(&f);
            nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, errno == ENOSPC ? "Not enough storage" : strerror(errno));
            o->failures++;
            if (errno == ENOSPC) { nx_msg(o->message, o->message_size, "Not enough storage"); st = NEXARC_IO; }
        } else if (st != NEXARC_OK) {
            nx_file_abort(&f);
        } else if (nx_file_commit(o, &f, mtime) != 0) {
            nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, strerror(errno));
            o->failures++;
        } else {
            nx_report(o, idx, name, NEXARC_ENTRY_OK, f.final_path, NULL);
            hl_map *m = malloc(sizeof(*m));
            if (m) {
                const char *raw = archive_entry_pathname(e);
                m->entry = nx_to_utf8(raw ? raw : "", NULL, "ISO-8859-1");
                m->out = strdup(f.final_path);
                m->next = written;
                written = m;
            }
        }
        free(name);
    }
    if (st == NEXARC_OK && r == ARCHIVE_FATAL) {
        nexarc_status c = classify_error(a, have_pw, o->message, o->message_size);
        st = (idx < 0 && c == NEXARC_DAMAGED) ? NEXARC_UNSUPPORTED : c;
    }
    if (st == NEXARC_OK) nx_progress(o->cb, total, total, "");
    while (written) { hl_map *nx = written->next; free(written->entry); free(written->out); free(written); written = nx; }
    free(buf);
    archive_read_free(a);
    return st;
}

/* ---------------- writing ---------------- */

static int la_setup_writer(struct archive *a, const nexarc_create_options *opt, int item_count, char *msg, size_t msz) {
    int level = opt->level < 0 ? 0 : opt->level > 9 ? 9 : opt->level;
    char o[128];
    int r = ARCHIVE_OK;
    switch (opt->format) {
    case NEXARC_FORMAT_ZIP:
        r = archive_write_set_format_zip(a);
        if (r == ARCHIVE_OK) archive_write_set_options(a, "zip:hdrcharset=UTF-8");
        if (r == ARCHIVE_OK) {
            if (level == 0) r = archive_write_set_options(a, "zip:compression=store");
            else {
                r = archive_write_set_options(a, "zip:compression=deflate");
                snprintf(o, sizeof(o), "zip:compression-level=%d", level);
                if (r == ARCHIVE_OK) r = archive_write_set_options(a, o);
            }
        }
        if (r == ARCHIVE_OK && opt->password && *opt->password) {
            r = archive_write_set_options(a, opt->zip_encryption == NEXARC_ENCRYPT_ZIPCRYPTO ? "zip:encryption=zipcrypt" : "zip:encryption=aes256");
            if (r == ARCHIVE_OK) r = archive_write_set_passphrase(a, opt->password);
        }
        break;
    case NEXARC_FORMAT_TAR: case NEXARC_FORMAT_TAR_GZ: case NEXARC_FORMAT_TAR_BZ2: case NEXARC_FORMAT_TAR_XZ:
    case NEXARC_FORMAT_TAR_ZST: case NEXARC_FORMAT_TAR_LZ4:
        r = archive_write_set_format_pax_restricted(a);
        break;
    case NEXARC_FORMAT_GZ: case NEXARC_FORMAT_BZ2: case NEXARC_FORMAT_XZ: case NEXARC_FORMAT_ZST: case NEXARC_FORMAT_LZ4:
        if (item_count != 1) { nx_msg(msg, msz, "This format holds exactly one file. Use a tar format for several files."); return -1; }
        r = archive_write_set_format_raw(a);
        break;
    case NEXARC_FORMAT_ISO:
        r = archive_write_set_format_iso9660(a);
        if (r == ARCHIVE_OK) archive_write_set_options(a, "iso9660:joliet=long,iso9660:rockridge,iso9660:volume-id=NEXUTILITY");
        break;
    default:
        nx_msg(msg, msz, "This format can't be created");
        return -1;
    }
    if (r != ARCHIVE_OK) goto fail;
    switch (opt->format) {
    case NEXARC_FORMAT_TAR_GZ: case NEXARC_FORMAT_GZ:
        r = archive_write_add_filter_gzip(a);
        if (r == ARCHIVE_OK) { snprintf(o, sizeof(o), "gzip:compression-level=%d", level); r = archive_write_set_options(a, o); }
        break;
    case NEXARC_FORMAT_TAR_BZ2: case NEXARC_FORMAT_BZ2:
        r = archive_write_add_filter_bzip2(a);
        if (r == ARCHIVE_OK) { snprintf(o, sizeof(o), "bzip2:compression-level=%d", level < 1 ? 1 : level); r = archive_write_set_options(a, o); }
        break;
    case NEXARC_FORMAT_TAR_XZ: case NEXARC_FORMAT_XZ:
        r = archive_write_add_filter_xz(a);
        if (r == ARCHIVE_OK) { snprintf(o, sizeof(o), "xz:compression-level=%d", level); r = archive_write_set_options(a, o); }
        if (r == ARCHIVE_OK) { snprintf(o, sizeof(o), "xz:threads=%d", opt->threads == 1 ? 1 : 0); archive_write_set_options(a, o); }
        break;
    case NEXARC_FORMAT_TAR_ZST: case NEXARC_FORMAT_ZST: {
        r = archive_write_add_filter_zstd(a);
        int zl = level == 0 ? 1 : level == 9 ? 19 : level * 2; /* 1..9 -> zstd 2..18, ultra 19 */
        if (r == ARCHIVE_OK) { snprintf(o, sizeof(o), "zstd:compression-level=%d", zl); r = archive_write_set_options(a, o); }
        if (r == ARCHIVE_OK && opt->threads != 1) archive_write_set_options(a, "zstd:threads=0");
        break;
    }
    case NEXARC_FORMAT_TAR_LZ4: case NEXARC_FORMAT_LZ4:
        r = archive_write_add_filter_lz4(a);
        if (r == ARCHIVE_OK) { snprintf(o, sizeof(o), "lz4:compression-level=%d", level < 1 ? 1 : level); r = archive_write_set_options(a, o); }
        break;
    default:
        break;
    }
    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) goto fail;
    return 0;
fail:
    nx_msg(msg, msz, "%s", archive_error_string(a) ? archive_error_string(a) : "Could not set up the archive");
    return -1;
}

nexarc_status nx_la_create(const char *output, const nexarc_item *items, int32_t count, const nexarc_create_options *opt,
                           const nexarc_callbacks *cb, char *msg, size_t msz) {
    struct archive *a = archive_write_new();
    if (!a) return NEXARC_ERROR;
    if (la_setup_writer(a, opt, count, msg, msz) != 0) { archive_write_free(a); return NEXARC_UNSUPPORTED; }
    if (archive_write_open_filename(a, output) != ARCHIVE_OK) {
        nx_msg(msg, msz, "Could not create the archive: %s", archive_error_string(a) ? archive_error_string(a) : "");
        archive_write_free(a);
        return NEXARC_IO;
    }
    uint64_t total = 0, done = 0;
    for (int32_t i = 0; i < count; i++) if (!items[i].is_dir) total += nx_file_size(items[i].source);
    char *buf = malloc(NX_BUF_SIZE);
    nexarc_status st = buf ? NEXARC_OK : NEXARC_ERROR;
    time_t now = time(NULL);
    struct archive_entry *e = archive_entry_new();
    for (int32_t i = 0; i < count && st == NEXARC_OK; i++) {
        const nexarc_item *it = &items[i];
        struct stat sb;
        if (lstat(it->source, &sb) != 0) { nx_msg(msg, msz, "Could not read %s", it->name); st = NEXARC_IO; break; }
        archive_entry_clear(e);
        archive_entry_copy_pathname(e, it->name);
        time_t t = opt->keep_dates ? sb.st_mtime : now;
        archive_entry_set_mtime(e, t, 0);
        int fd = -1;
        if (it->is_dir || S_ISDIR(sb.st_mode)) {
            archive_entry_set_filetype(e, AE_IFDIR);
            archive_entry_set_perm(e, 0755);
        } else if (S_ISLNK(sb.st_mode)) {
            char target[NX_PATH_MAX];
            ssize_t l = readlink(it->source, target, sizeof(target) - 1);
            if (l < 0) continue;
            target[l] = 0;
            archive_entry_set_filetype(e, AE_IFLNK);
            archive_entry_set_perm(e, 0755);
            archive_entry_copy_symlink(e, target);
        } else {
            fd = open(it->source, O_RDONLY);
            if (fd < 0) { nx_msg(msg, msz, "Could not read %s", it->name); st = NEXARC_IO; break; }
            archive_entry_set_filetype(e, AE_IFREG);
            archive_entry_set_perm(e, 0644);
            archive_entry_set_size(e, sb.st_size);
        }
        int r = archive_write_header(a, e);
        if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
            nx_msg(msg, msz, "%s", archive_error_string(a) ? archive_error_string(a) : "Could not add a file");
            if (fd >= 0) close(fd);
            st = NEXARC_ERROR;
            break;
        }
        if (fd >= 0) {
            for (;;) {
                ssize_t got = read(fd, buf, NX_BUF_SIZE);
                if (got < 0 && errno == EINTR) continue;
                if (got < 0) { nx_msg(msg, msz, "Could not read %s", it->name); st = NEXARC_IO; break; }
                if (got == 0) break;
                if (archive_write_data(a, buf, (size_t)got) < 0) {
                    nx_msg(msg, msz, "%s", archive_error_string(a) ? archive_error_string(a) : "Write failed");
                    st = errno == ENOSPC ? NEXARC_IO : NEXARC_ERROR;
                    break;
                }
                done += (uint64_t)got;
                if (nx_progress(cb, done, total, it->name)) { st = NEXARC_CANCELLED; break; }
            }
            close(fd);
        }
    }
    archive_entry_free(e);
    free(buf);
    if (st == NEXARC_OK) {
        if (archive_write_close(a) != ARCHIVE_OK) {
            nx_msg(msg, msz, "%s", archive_error_string(a) ? archive_error_string(a) : "Could not finish the archive");
            st = NEXARC_IO;
        }
    } else {
        archive_write_fail(a);
    }
    archive_write_free(a);
    if (st != NEXARC_OK) unlink(output);
    else nx_progress(cb, total, total, "");
    return st;
}

/* ---------------- zip repair ---------------- */

nexarc_status nexarc_repair_zip(const char *input, const char *output, const char *password,
                                const nexarc_callbacks *cb, char *message, size_t message_size) {
    nx_locale loc;
    nx_locale_enter(&loc);
    struct archive *in = archive_read_new();
    archive_read_support_format_zip_streamable(in);
    if (password && *password) archive_read_add_passphrase(in, password);
    if (archive_read_open_filename(in, input, 128 * 1024) != ARCHIVE_OK) {
        nx_msg(message, message_size, "Could not open the zip");
        archive_read_free(in);
        nx_locale_leave(&loc);
        return NEXARC_UNSUPPORTED;
    }
    struct archive *out = archive_write_new();
    archive_write_set_format_zip(out);
    archive_write_set_options(out, "zip:hdrcharset=UTF-8");
    if (archive_write_open_filename(out, output) != ARCHIVE_OK) {
        nx_msg(message, message_size, "Could not create the repaired zip");
        archive_read_free(in); archive_write_free(out);
        nx_locale_leave(&loc);
        return NEXARC_IO;
    }
    nexarc_extract_options xo;
    memset(&xo, 0, sizeof(xo));
    nx_out o;
    nx_out_init(&o, NULL, &xo, cb, nx_file_size(input), message, message_size);
    char tmpl[NX_PATH_MAX];
    const char *td = getenv("TMPDIR");
    char *buf = malloc(NX_BUF_SIZE);
    uint64_t total = nx_file_size(input);
    struct archive_entry *e;
    int32_t idx = -1, kept = 0;
    nexarc_status st = buf ? NEXARC_OK : NEXARC_ERROR;
    int r;
    while (st == NEXARC_OK && ((r = archive_read_next_header(in, &e)) == ARCHIVE_OK || r == ARCHIVE_WARN)) {
        idx++;
        char *name = nx_to_utf8(archive_entry_pathname(e), NULL, "CP437");
        if (nx_progress(cb, (uint64_t)archive_filter_bytes(in, -1), total, name)) { free(name); st = NEXARC_CANCELLED; break; }
        if (archive_entry_filetype(e) == AE_IFDIR) {
            struct archive_entry *d = archive_entry_clone(e);
            archive_entry_copy_pathname(d, name);
            archive_write_header(out, d);
            archive_entry_free(d);
            nx_report(&o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
            free(name);
            continue;
        }
        /* decode into a temp file first so a broken entry never lands half-written in the output */
        snprintf(tmpl, sizeof(tmpl), "%s/nexrepair-XXXXXX", td && *td ? td : "/tmp");
        int fd = mkstemp(tmpl);
        if (fd < 0) { free(name); st = NEXARC_IO; break; }
        unlink(tmpl);
        int bad = 0;
        uint64_t size = 0;
        for (;;) {
            la_ssize_t got = archive_read_data(in, buf, NX_BUF_SIZE);
            if (got == 0) break;
            if (got < 0) { bad = 1; break; }
            if (write(fd, buf, (size_t)got) != got) { bad = 2; break; }
            size += (uint64_t)got;
        }
        if (bad) {
            nx_report(&o, idx, name, NEXARC_ENTRY_DAMAGED, NULL, bad == 2 ? "Not enough storage" : archive_error_string(in));
            o.failures++;
            close(fd);
            free(name);
            if (bad == 2) { st = NEXARC_IO; break; }
            if (archive_errno(in) == ARCHIVE_FATAL) break;
            continue;
        }
        struct archive_entry *w = archive_entry_new();
        archive_entry_copy_pathname(w, name);
        archive_entry_set_filetype(w, AE_IFREG);
        archive_entry_set_perm(w, 0644);
        archive_entry_set_size(w, (la_int64_t)size);
        if (archive_entry_mtime_is_set(e)) archive_entry_set_mtime(w, archive_entry_mtime(e), 0);
        if (archive_write_header(out, w) != ARCHIVE_OK) { archive_entry_free(w); close(fd); free(name); st = NEXARC_ERROR; break; }
        archive_entry_free(w);
        lseek(fd, 0, SEEK_SET);
        for (;;) {
            ssize_t got = read(fd, buf, NX_BUF_SIZE);
            if (got <= 0) break;
            if (archive_write_data(out, buf, (size_t)got) < 0) { st = NEXARC_IO; break; }
        }
        close(fd);
        nx_report(&o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
        kept++;
        free(name);
    }
    if (st == NEXARC_OK && r == ARCHIVE_FATAL && idx < 0) {
        const char *err = archive_error_string(in);
        if (err && strcasestr(err, "passphrase")) { st = password ? NEXARC_BAD_PASSWORD : NEXARC_NEED_PASSWORD; }
        else { nx_msg(message, message_size, "No readable entries were found"); st = NEXARC_DAMAGED; }
    }
    free(buf);
    archive_read_free(in);
    if (st == NEXARC_OK && archive_write_close(out) != ARCHIVE_OK) st = NEXARC_IO;
    archive_write_free(out);
    nx_locale_leave(&loc);
    if (st != NEXARC_OK || kept == 0) {
        unlink(output);
        if (st == NEXARC_OK) { nx_msg(message, message_size, "No readable entries were found"); st = NEXARC_DAMAGED; }
        return st;
    }
    return o.failures ? NEXARC_PARTIAL : NEXARC_OK;
}
