/* nexarc: RAR engine through the UnRAR library (rar 1.5 to 7, rar5, passwords, encrypted headers, volumes).
 * UnRAR decodes in test mode and hands the data to us, so every file is written by nexarc's safe writer. */
#if !defined(__APPLE__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#include "nexarc_private.h"
#include "nex_unrar.h"

#include <errno.h>
#include <stdlib.h>
#include <string.h>

static nexarc_status rar_open_status(int code, const char *path, int have_pw, char *msg, size_t msz) {
    switch (code) {
    case NEXRAR_EOPEN: nx_msg(msg, msz, "Could not open %s", path); return NEXARC_IO;
    case NEXRAR_MISSING_PASSWORD: nx_msg(msg, msz, "This archive needs a password"); return NEXARC_NEED_PASSWORD;
    case NEXRAR_BAD_PASSWORD: nx_msg(msg, msz, "Wrong password"); return NEXARC_BAD_PASSWORD;
    case NEXRAR_NO_MEMORY: nx_msg(msg, msz, "Not enough memory to open this archive"); return NEXARC_ERROR;
    case NEXRAR_BAD_DATA: case NEXRAR_BAD_ARCHIVE:
        if (have_pw) { nx_msg(msg, msz, "Wrong password, or the archive is damaged"); return NEXARC_BAD_PASSWORD; }
        nx_msg(msg, msz, "The archive is damaged");
        return NEXARC_DAMAGED;
    default: nx_msg(msg, msz, "Not a RAR archive NexUtility can open"); return NEXARC_UNSUPPORTED;
    }
}

/* Errors from reading headers or processing (r is still open). */
static nexarc_status rar_error(nexrar *r, int code, int encrypted, int have_pw, char *msg, size_t msz) {
    const char *missing = nexrar_missing_volume(r);
    if (missing && *missing) {
        const char *b = strrchr(missing, '/');
        nx_msg(msg, msz, "Missing part: %s", b ? b + 1 : missing);
        return NEXARC_MISSING_VOLUME;
    }
    if (code == NEXRAR_MISSING_PASSWORD || (nexrar_password_requested(r) && !have_pw)) {
        nx_msg(msg, msz, "This archive needs a password");
        return NEXARC_NEED_PASSWORD;
    }
    if (code == NEXRAR_BAD_PASSWORD || ((code == NEXRAR_BAD_DATA || code == NEXRAR_BAD_ARCHIVE) && have_pw &&
                                        (encrypted || (nexrar_archive_flags(r) & 4)))) {
        nx_msg(msg, msz, "Wrong password");
        return NEXARC_BAD_PASSWORD;
    }
    if (code == NEXRAR_LARGE_DICT) { nx_msg(msg, msz, "This archive needs more than 4 GB of memory to decode"); return NEXARC_UNSUPPORTED; }
    if (code == NEXRAR_UNKNOWN_FORMAT) { nx_msg(msg, msz, "This RAR version or method isn't supported"); return NEXARC_UNSUPPORTED; }
    if (code == NEXRAR_EOPEN) { nx_msg(msg, msz, "A part of the archive could not be opened"); return NEXARC_MISSING_VOLUME; }
    nx_msg(msg, msz, "The archive is damaged");
    return NEXARC_DAMAGED;
}

nexarc_status nx_rar_list(const char *const *v, int32_t n, const nexarc_open_options *open, const nexarc_callbacks *cb,
                          char *msg, size_t msz) {
    (void)n;
    int have_pw = open && open->password && *open->password;
    int code;
    nexrar *r = nexrar_open(v[0], 0, have_pw ? open->password : NULL, &code);
    if (!r) return rar_open_status(code, v[0], have_pw, msg, msz);
    nexrar_header *h = malloc(sizeof(*h));
    nexarc_status st = h ? NEXARC_OK : NEXARC_ERROR;
    int32_t idx = 0;
    while (st == NEXARC_OK) {
        code = nexrar_next(r, h);
        if (code == NEXRAR_END) break;
        if (code != NEXRAR_OK) { st = rar_error(r, code, 0, have_pw, msg, msz); break; }
        if (!h->split_before) {
            nexarc_entry e;
            memset(&e, 0, sizeof(e));
            e.index = idx++;
            e.path = h->name;
            e.size = h->size;
            e.packed = h->packed;
            e.crc = h->crc;
            e.has_crc = !h->is_dir && !h->is_symlink;
            e.mtime = h->mtime;
            e.is_dir = h->is_dir;
            e.is_symlink = h->is_symlink;
            e.is_hardlink = h->is_hardlink;
            e.link_target = (h->is_symlink || h->is_hardlink) ? h->link_target : NULL;
            e.is_encrypted = h->is_encrypted || (nexrar_archive_flags(r) & 4);
            if (cb && cb->entry && cb->entry(cb->ctx, &e)) { st = NEXARC_CANCELLED; break; }
        }
        code = nexrar_process(r, NULL, NULL);
        if (code != NEXRAR_OK) { st = rar_error(r, code, h->is_encrypted, have_pw, msg, msz); break; }
    }
    free(h);
    nexrar_close(r);
    return st;
}

typedef struct {
    nx_out *o;
    nx_file *f;            /* NULL in test mode */
    uint64_t done, total, since;
    const char *name;
    int why;               /* 1 cancel, 2 limit, 3 write error */
    int write_errno;
} rar_sink;

static int rar_data(void *ctx, const unsigned char *data, size_t len) {
    rar_sink *s = ctx;
    int rc = s->f ? nx_file_write(s->o, s->f, data, len) : nx_count(s->o, len);
    if (rc == -2) { s->why = 2; return 1; }
    if (rc == -1) { s->why = 3; s->write_errno = errno; return 1; }
    s->done += len;
    s->since += len;
    if (s->since >= (4u << 20)) {
        s->since = 0;
        if (nx_progress(s->o->cb, s->done, s->total, s->name)) { s->why = 1; return 1; }
    }
    return 0;
}

typedef struct { char data[4096]; size_t len; } link_buf;
static int rar_link_data(void *ctx, const unsigned char *data, size_t len) {
    link_buf *b = ctx;
    size_t room = sizeof(b->data) - 1 - b->len;
    if (len > room) len = room;
    memcpy(b->data + b->len, data, len);
    b->len += len;
    return 0;
}

typedef struct rar_written { char *entry; char *out; struct rar_written *next; } rar_written;

nexarc_status nx_rar_extract(const char *const *v, int32_t n, const nexarc_open_options *open, nx_out *o) {
    (void)n;
    int have_pw = open && open->password && *open->password;
    int code;
    /* total for progress: one header pass */
    uint64_t total = 0;
    {
        nexrar *l = nexrar_open(v[0], 0, have_pw ? open->password : NULL, &code);
        if (!l) return rar_open_status(code, v[0], have_pw, o->message, o->message_size);
        nexrar_header *h = malloc(sizeof(*h));
        int32_t idx = 0;
        while (h && nexrar_next(l, h) == NEXRAR_OK) {
            if (!h->split_before) { if (nx_selected(o, idx)) total += h->size; idx++; }
            if (nexrar_process(l, NULL, NULL) != NEXRAR_OK) break;
        }
        free(h);
        nexrar_close(l);
    }
    nexrar *r = nexrar_open(v[0], 1, have_pw ? open->password : NULL, &code);
    if (!r) return rar_open_status(code, v[0], have_pw, o->message, o->message_size);
    nexrar_header *h = malloc(sizeof(*h));
    nexarc_status st = h ? NEXARC_OK : NEXARC_ERROR;
    rar_written *written = NULL;
    rar_sink sink;
    memset(&sink, 0, sizeof(sink));
    sink.o = o;
    sink.total = total;
    int32_t idx = -1;
    while (st == NEXARC_OK) {
        code = nexrar_next(r, h);
        if (code == NEXRAR_END) break;
        if (code != NEXRAR_OK) { st = rar_error(r, code, 0, have_pw, o->message, o->message_size); break; }
        if (h->split_before) { nexrar_process(r, NULL, NULL); continue; }
        idx++;
        const char *name = h->name;
        if (!nx_selected(o, idx) || h->is_dir || h->is_symlink || h->is_hardlink) {
            int processed = 0;
            if (nx_selected(o, idx)) {
                char full[NX_PATH_MAX], rel[NX_PATH_MAX];
                const char *why = NULL;
                if (h->is_dir) {
                    if (o->dest) {
                        nexarc_entry_result res = nx_prepare(o, name, 1, full, sizeof(full), rel, sizeof(rel), &why);
                        if (res == NEXARC_ENTRY_BLOCKED_PATH || res == NEXARC_ENTRY_FAILED) { nx_report(o, idx, name, res, NULL, why); o->failures++; }
                        else if (res == NEXARC_ENTRY_OK) nx_report(o, idx, name, NEXARC_ENTRY_OK, full, NULL);
                    } else nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
                } else if (h->is_symlink) {
                    if (!h->link_target[0]) {
                        /* RAR 3.x stores a unix link's target as the file data */
                        link_buf lb = { 0 };
                        code = nexrar_process(r, rar_link_data, &lb);
                        if (code != NEXRAR_OK) { st = rar_error(r, code, h->is_encrypted, have_pw, o->message, o->message_size); break; }
                        snprintf(h->link_target, sizeof(h->link_target), "%.*s", (int)lb.len, lb.data);
                        processed = 1;
                    }
                    if (!h->link_target[0]) nx_report(o, idx, name, NEXARC_ENTRY_SKIPPED_LINK, NULL, "Link skipped");
                    else if (!o->dest) nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
                    else if (o->opt->keep_symlinks && !o->opt->flatten) {
                        char safe[NX_PATH_MAX];
                        if (nexarc_safe_relative_path(name, safe, sizeof(safe))) {
                            const char *strip = o->opt->strip_prefix, *relp = safe;
                            if (strip && *strip) { size_t sl = strlen(strip); if (strncmp(safe, strip, sl) == 0 && safe[sl] == '/') relp = safe + sl + 1; }
                            nx_defer_link(o, idx, name, relp, h->link_target);
                        } else nx_report(o, idx, name, NEXARC_ENTRY_BLOCKED_PATH, NULL, "Blocked: the path points outside the destination");
                    } else nx_report(o, idx, name, NEXARC_ENTRY_SKIPPED_LINK, NULL, "Link skipped");
                } else { /* hard link / file copy: copy the earlier file */
                    if (!o->dest) nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL);
                    else {
                        const char *src = NULL;
                        for (rar_written *w = written; w; w = w->next) if (strcmp(w->entry, h->link_target) == 0) { src = w->out; break; }
                        nexarc_entry_result res = nx_prepare(o, name, 0, full, sizeof(full), rel, sizeof(rel), &why);
                        nx_file f;
                        if (res != NEXARC_ENTRY_OK) { nx_report(o, idx, name, res, NULL, why); if (res != NEXARC_ENTRY_SKIPPED_EXISTS) o->failures++; }
                        else if (!src || nx_file_open(&f, full) != 0) { nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, "The linked file is missing"); o->failures++; }
                        else if (nx_copy_file(o, src, &f) != 0 || nx_file_commit(o, &f, h->mtime) != 0) { nx_file_abort(&f); nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, "Could not copy the linked file"); o->failures++; }
                        else nx_report(o, idx, name, NEXARC_ENTRY_OK, f.final_path, NULL);
                    }
                }
            }
            if (!processed) {
                code = nexrar_process(r, NULL, NULL);
                if (code != NEXRAR_OK) { st = rar_error(r, code, h->is_encrypted, have_pw, o->message, o->message_size); break; }
            }
            continue;
        }
        if (h->is_encrypted && !have_pw) { nx_msg(o->message, o->message_size, "This archive needs a password"); st = NEXARC_NEED_PASSWORD; break; }
        sink.name = name;
        sink.why = 0;
        nx_file f;
        char full[NX_PATH_MAX], rel[NX_PATH_MAX];
        const char *why = NULL;
        if (o->dest) {
            nexarc_entry_result res = nx_prepare(o, name, 0, full, sizeof(full), rel, sizeof(rel), &why);
            if (res != NEXARC_ENTRY_OK || nx_file_open(&f, full) != 0) {
                if (res == NEXARC_ENTRY_OK) { res = NEXARC_ENTRY_FAILED; why = strerror(errno); }
                nx_report(o, idx, name, res, NULL, why);
                if (res != NEXARC_ENTRY_SKIPPED_EXISTS) o->failures++;
                code = nexrar_process(r, NULL, NULL);
                if (code != NEXRAR_OK) { st = rar_error(r, code, h->is_encrypted, have_pw, o->message, o->message_size); break; }
                continue;
            }
            sink.f = &f;
        } else sink.f = NULL;
        if (nx_progress(o->cb, sink.done, total, name)) { if (sink.f) nx_file_abort(&f); st = NEXARC_CANCELLED; break; }
        code = nexrar_process(r, rar_data, &sink);
        if (code == NEXRAR_ABORTED) {
            if (sink.f) nx_file_abort(&f);
            if (sink.why == 1) st = NEXARC_CANCELLED;
            else if (sink.why == 2) st = NEXARC_LIMIT;
            else {
                nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, sink.write_errno == ENOSPC ? "Not enough storage" : strerror(sink.write_errno));
                o->failures++;
                nx_msg(o->message, o->message_size, sink.write_errno == ENOSPC ? "Not enough storage" : "Could not write a file");
                st = NEXARC_IO;
            }
            break;
        }
        if (code != NEXRAR_OK) {
            if (sink.f) nx_file_abort(&f);
            nexarc_status e = rar_error(r, code, h->is_encrypted, have_pw, o->message, o->message_size);
            if (e == NEXARC_DAMAGED) {
                nx_report(o, idx, name, NEXARC_ENTRY_DAMAGED, NULL, "CRC or data error");
                o->failures++;
                if (o->message && o->message_size) o->message[0] = 0;
                continue; /* the next header may still be fine */
            }
            st = e;
            break;
        }
        if (!sink.f) { nx_report(o, idx, name, NEXARC_ENTRY_OK, NULL, NULL); continue; }
        if (nx_file_commit(o, &f, h->mtime) != 0) { nx_report(o, idx, name, NEXARC_ENTRY_FAILED, NULL, strerror(errno)); o->failures++; continue; }
        nx_report(o, idx, name, NEXARC_ENTRY_OK, f.final_path, NULL);
        rar_written *w = malloc(sizeof(*w));
        if (w) { w->entry = strdup(name); w->out = strdup(f.final_path); w->next = written; written = w; }
    }
    if (st == NEXARC_OK) nx_progress(o->cb, total, total, "");
    while (written) { rar_written *nx = written->next; free(written->entry); free(written->out); free(written); written = nx; }
    free(h);
    nexrar_close(r);
    return st;
}
