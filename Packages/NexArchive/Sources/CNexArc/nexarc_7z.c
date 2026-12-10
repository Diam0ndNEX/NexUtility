/* nexarc: 7z engine through PLzmaSDK's C API (7-Zip code: LZMA/LZMA2/PPMd/BCJ, AES-256, volumes). */
#if !defined(__APPLE__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#include "nexarc_private.h"
#include "libplzma.h"

#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

/* ---- progress and cancel (abort must come from another thread: PLzma reports progress under its lock) ---- */

typedef struct {
    const nexarc_callbacks *cb;
    atomic_int cancel;
    atomic_int done;
    plzma_decoder *decoder;
    plzma_encoder *encoder;
    uint64_t total;
    pthread_t watcher;
    int watching;
} z_progress;

static void z_progress_cb(void *context, const char *path, const double progress) {
    z_progress *p = context;
    if (!p || atomic_load(&p->cancel)) return;
    uint64_t total = p->total ? p->total : 1000000;
    if (nx_progress(p->cb, (uint64_t)(progress * (double)total), total, path)) atomic_store(&p->cancel, 1);
}

static void *z_watch(void *arg) {
    z_progress *p = arg;
    while (!atomic_load(&p->done)) {
        if (atomic_load(&p->cancel)) {
            if (p->decoder) plzma_decoder_abort(p->decoder);
            if (p->encoder) plzma_encoder_abort(p->encoder);
            break;
        }
        usleep(50 * 1000);
    }
    return NULL;
}

static void z_watch_start(z_progress *p) {
    atomic_store(&p->done, 0);
    p->watching = pthread_create(&p->watcher, NULL, z_watch, p) == 0;
}

static void z_watch_stop(z_progress *p) {
    atomic_store(&p->done, 1);
    if (p->watching) pthread_join(p->watcher, NULL);
    p->watching = 0;
}

static const char *z_exc_what(plzma_exception_ptr e) {
    const char *w = e ? plzma_exception_what_utf8_string(e) : NULL;
    return w ? w : "";
}

/* ---- encrypted header detection: 7z start header -> next header; encoded header with an AES coder ---- */

static int z_header_is_encrypted(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    unsigned char sh[32];
    int enc = 0;
    if (fread(sh, 1, 32, f) == 32) {
        uint64_t off = 0, size = 0;
        for (int i = 0; i < 8; i++) { off |= (uint64_t)sh[12 + i] << (8 * i); size |= (uint64_t)sh[20 + i] << (8 * i); }
        if (size > 0 && size < (1u << 20) && fseeko(f, (off_t)(32 + off), SEEK_SET) == 0) {
            unsigned char *b = malloc((size_t)size);
            if (b && fread(b, 1, (size_t)size, f) == size && b[0] == 0x17) {
                /* AES-256 + SHA-256 coder id 06 F1 07 01 */
                for (uint64_t i = 0; i + 4 <= size; i++)
                    if (b[i] == 0x06 && b[i + 1] == 0xF1 && b[i + 2] == 0x07 && b[i + 3] == 0x01) { enc = 1; break; }
            }
            free(b);
        }
    }
    fclose(f);
    return enc;
}

/* Opens a decoder over one file or a split set (.7z.001, .002 ...). */
static nexarc_status z_open(const char *const *v, int32_t n, const nexarc_open_options *open, plzma_decoder *out,
                            z_progress *prog, char *msg, size_t msz) {
    plzma_in_stream stream;
    if (n == 1) {
        plzma_path p = plzma_path_create_with_utf8_string(v[0]);
        stream = plzma_in_stream_create_with_path(&p);
        plzma_path_release(&p);
    } else {
        plzma_in_stream_array arr = plzma_in_stream_array_create_with_capacity((plzma_size_t)n);
        for (int32_t i = 0; i < n; i++) {
            plzma_path p = plzma_path_create_with_utf8_string(v[i]);
            plzma_in_stream s = plzma_in_stream_create_with_path(&p);
            plzma_path_release(&p);
            plzma_in_stream_array_add(&arr, &s);
            plzma_in_stream_release(&s);
        }
        stream = plzma_in_stream_create_with_stream_arraym(&arr);
        plzma_in_stream_array_release(&arr);
    }
    if (stream.exception) {
        nx_msg(msg, msz, "Could not open the archive");
        plzma_exception_release(stream.exception);
        plzma_in_stream_release(&stream);
        return NEXARC_IO;
    }
    plzma_context ctx = { prog, NULL };
    *out = plzma_decoder_create(&stream, plzma_file_type_7z, ctx);
    plzma_in_stream_release(&stream);
    if (out->exception) {
        nx_msg(msg, msz, "%s", z_exc_what(out->exception));
        plzma_exception_release(out->exception);
        plzma_decoder_release(out);
        return NEXARC_ERROR;
    }
    plzma_decoder_set_progress_delegate_utf8_callback(out, z_progress_cb);
    int have_pw = open && open->password && *open->password;
    if (have_pw) plzma_decoder_set_password_utf8_string(out, open->password);
    prog->decoder = out;
    z_watch_start(prog);
    bool ok = plzma_decoder_open(out);
    z_watch_stop(prog);
    if (!ok) {
        int enc = z_header_is_encrypted(v[0]);
        if (out->exception) { plzma_exception_release(out->exception); out->exception = NULL; }
        plzma_decoder_release(out);
        if (atomic_load(&prog->cancel)) return NEXARC_CANCELLED;
        if (enc) {
            nx_msg(msg, msz, have_pw ? "Wrong password" : "This archive needs a password");
            return have_pw ? NEXARC_BAD_PASSWORD : NEXARC_NEED_PASSWORD;
        }
        for (int32_t i = 0; i < n; i++) if (access(v[i], R_OK) != 0) { nx_msg(msg, msz, "Missing part: %s", v[i]); return NEXARC_MISSING_VOLUME; }
        nx_msg(msg, msz, n > 1 ? "The archive is damaged or a part is missing" : "The archive is damaged or incomplete");
        return NEXARC_DAMAGED;
    }
    return NEXARC_OK;
}

nexarc_status nx_7z_list(const char *const *v, int32_t n, const nexarc_open_options *open, const nexarc_callbacks *cb,
                         char *msg, size_t msz) {
    z_progress prog;
    memset(&prog, 0, sizeof(prog));
    prog.cb = NULL; /* opening reports nothing */
    plzma_decoder d;
    nexarc_status st = z_open(v, n, open, &d, &prog, msg, msz);
    if (st != NEXARC_OK) return st;
    plzma_size_t count = plzma_decoder_count(&d);
    for (plzma_size_t i = 0; i < count && st == NEXARC_OK; i++) {
        plzma_item item = plzma_decoder_item_at(&d, i);
        if (item.exception) { plzma_exception_release(item.exception); plzma_item_release(&item); st = NEXARC_DAMAGED; break; }
        plzma_path p = plzma_item_path(&item);
        const char *ps = plzma_path_utf8_string(&p);
        nexarc_entry e;
        memset(&e, 0, sizeof(e));
        e.index = (int32_t)plzma_item_index(&item);
        e.path = ps ? ps : "";
        e.size = plzma_item_size(&item);
        e.packed = plzma_item_pack_size(&item);
        e.crc = plzma_item_crc32(&item);
        e.is_dir = plzma_item_is_dir(&item);
        e.has_crc = !e.is_dir && e.crc != 0;
        e.mtime = (int64_t)plzma_item_modification_time(&item);
        e.is_encrypted = plzma_item_encrypted(&item);
        if (cb && cb->entry && cb->entry(cb->ctx, &e)) st = NEXARC_CANCELLED;
        plzma_path_release(&p);
        plzma_item_release(&item);
    }
    plzma_decoder_release(&d);
    return st;
}

typedef struct { char tmp[NX_PATH_MAX]; char final_path[NX_PATH_MAX]; char *entry; int32_t index; int64_t mtime; } z_target;

nexarc_status nx_7z_extract(const char *const *v, int32_t n, const nexarc_open_options *open, nx_out *o) {
    z_progress prog;
    memset(&prog, 0, sizeof(prog));
    prog.cb = o->cb;
    plzma_decoder d;
    nexarc_status st = z_open(v, n, open, &d, &prog, o->message, o->message_size);
    if (st != NEXARC_OK) return st;
    int have_pw = open && open->password && *open->password;
    plzma_size_t count = plzma_decoder_count(&d);
    z_target *targets = calloc(count ? count : 1, sizeof(z_target));
    plzma_item_out_stream_array map = plzma_item_out_stream_array_create(count ? count : 1);
    plzma_item_array test_items = plzma_item_array_create(count ? count : 1);
    int32_t ntargets = 0;
    uint64_t planned = 0;
    int any_encrypted = 0;
    for (plzma_size_t i = 0; i < count && st == NEXARC_OK; i++) {
        if (!nx_selected(o, (int32_t)i)) continue;
        plzma_item item = plzma_decoder_item_at(&d, i);
        plzma_path p = plzma_item_path(&item);
        const char *ps = plzma_path_utf8_string(&p);
        char *name = strdup(ps ? ps : "");
        plzma_path_release(&p);
        int is_dir = plzma_item_is_dir(&item);
        if (plzma_item_encrypted(&item)) any_encrypted = 1;
        if (is_dir) {
            if (o->dest) {
                char full[NX_PATH_MAX], rel[NX_PATH_MAX];
                const char *why;
                nexarc_entry_result r = nx_prepare(o, name, 1, full, sizeof(full), rel, sizeof(rel), &why);
                if (r == NEXARC_ENTRY_BLOCKED_PATH || r == NEXARC_ENTRY_FAILED) { nx_report(o, (int32_t)i, name, r, NULL, why); o->failures++; }
                else if (r == NEXARC_ENTRY_OK) nx_report(o, (int32_t)i, name, NEXARC_ENTRY_OK, full, NULL);
            } else nx_report(o, (int32_t)i, name, NEXARC_ENTRY_OK, NULL, NULL);
            free(name);
            plzma_item_release(&item);
            continue;
        }
        planned += plzma_item_size(&item);
        if (!o->dest) {
            plzma_item_array_add(&test_items, &item);
            targets[ntargets].entry = name;
            targets[ntargets].index = (int32_t)i;
            ntargets++;
            plzma_item_release(&item);
            continue;
        }
        char full[NX_PATH_MAX], rel[NX_PATH_MAX];
        const char *why;
        nexarc_entry_result r = nx_prepare(o, name, 0, full, sizeof(full), rel, sizeof(rel), &why);
        if (r != NEXARC_ENTRY_OK) {
            nx_report(o, (int32_t)i, name, r, NULL, why);
            if (r != NEXARC_ENTRY_SKIPPED_EXISTS) o->failures++;
            planned -= plzma_item_size(&item);
            free(name);
            plzma_item_release(&item);
            continue;
        }
        z_target *t = &targets[ntargets];
        snprintf(t->final_path, sizeof(t->final_path), "%s", full);
        char dir[NX_PATH_MAX];
        snprintf(dir, sizeof(dir), "%s", full);
        char *slash = strrchr(dir, '/');
        if (slash) *slash = 0;
        snprintf(t->tmp, sizeof(t->tmp), "%s/.nexpart-%08x%04x", dir, (unsigned)arc4random(), (unsigned)(ntargets & 0xFFFF));
        t->entry = name;
        t->index = (int32_t)i;
        t->mtime = (int64_t)plzma_item_modification_time(&item);
        plzma_path tp = plzma_path_create_with_utf8_string(t->tmp);
        plzma_out_stream os = plzma_out_stream_create_with_path(&tp);
        plzma_path_release(&tp);
        plzma_item_out_stream_array_add(&map, &item, &os);
        plzma_out_stream_release(&os);
        plzma_item_release(&item);
        ntargets++;
    }
    if (st == NEXARC_OK && any_encrypted && !have_pw) {
        nx_msg(o->message, o->message_size, "This archive needs a password");
        st = NEXARC_NEED_PASSWORD;
    }
    /* sizes in 7z headers are exact, so the bomb guard can decide before writing anything */
    if (st == NEXARC_OK && o->opt) {
        if ((o->opt->max_total_bytes && planned > o->opt->max_total_bytes) ||
            (o->opt->max_ratio && o->archive_size && planned > (64ull << 20) && planned / o->archive_size > o->opt->max_ratio)) {
            o->limit_hit = 1;
            st = NEXARC_LIMIT;
        }
    }
    if (st == NEXARC_OK && ntargets > 0) {
        prog.total = planned;
        prog.decoder = &d;
        z_watch_start(&prog);
        bool ok = o->dest ? plzma_decoder_extract_item_out_stream_array(&d, &map) : plzma_decoder_test_items(&d, &test_items);
        z_watch_stop(&prog);
        if (atomic_load(&prog.cancel)) st = NEXARC_CANCELLED;
        else if (!ok) {
            const char *what = z_exc_what(d.exception);
            if (strstr(what, "WRONG_PASSWORD") || ((strstr(what, "CRC_ERROR") || strstr(what, "DATA_ERROR")) && any_encrypted)) {
                nx_msg(o->message, o->message_size, "Wrong password");
                st = NEXARC_BAD_PASSWORD;
            } else if (strstr(what, "UNSUPPORTED_METHOD")) {
                nx_msg(o->message, o->message_size, "This archive uses a compression method NexUtility can't decode");
                st = NEXARC_UNSUPPORTED;
            } else {
                nx_msg(o->message, o->message_size, "The archive is damaged (%s)",
                       strstr(what, "CRC") ? "CRC error" : strstr(what, "UNEXPECTED_END") ? "it ends too early" : "data error");
                st = NEXARC_DAMAGED;
            }
        }
        if (d.exception) { plzma_exception_release(d.exception); d.exception = NULL; }
        o->written += st == NEXARC_OK ? planned : 0;
    }
    /* commit or clean up */
    for (int32_t i = 0; i < ntargets; i++) {
        z_target *t = &targets[i];
        if (!o->dest) {
            if (st == NEXARC_OK) nx_report(o, t->index, t->entry, NEXARC_ENTRY_OK, NULL, NULL);
        } else if (st == NEXARC_OK) {
            struct stat sb;
            if (lstat(t->tmp, &sb) != 0) {
                /* empty files: PLzma may not create anything */
                FILE *f = fopen(t->tmp, "wb");
                if (f) fclose(f);
            }
            if (t->mtime > 0 && o->opt && o->opt->keep_dates) {
                struct timeval tv[2] = { { (time_t)t->mtime, 0 }, { (time_t)t->mtime, 0 } };
                utimes(t->tmp, tv);
            }
            if (o->opt && o->opt->existing != NEXARC_EXISTING_REPLACE && lstat(t->final_path, &sb) == 0) {
                /* appeared meanwhile: keep both */
                char base[NX_PATH_MAX];
                snprintf(base, sizeof(base), "%s", t->final_path);
                for (int k = 2; k < 100000 && lstat(t->final_path, &sb) == 0; k++) snprintf(t->final_path, sizeof(t->final_path), "%s %d", base, k);
            }
            if (rename(t->tmp, t->final_path) == 0) nx_report(o, t->index, t->entry, NEXARC_ENTRY_OK, t->final_path, NULL);
            else { unlink(t->tmp); nx_report(o, t->index, t->entry, NEXARC_ENTRY_FAILED, NULL, strerror(errno)); o->failures++; }
        } else {
            unlink(t->tmp);
        }
        free(t->entry);
    }
    if (st == NEXARC_OK) nx_progress(o->cb, planned, planned, "");
    free(targets);
    plzma_item_array_release(&test_items);
    plzma_item_out_stream_array_release(&map);
    plzma_decoder_release(&d);
    return st;
}

nexarc_status nx_7z_create(const char *output, const nexarc_item *items, int32_t count, const nexarc_create_options *opt,
                           const nexarc_callbacks *cb, char *msg, size_t msz) {
    z_progress prog;
    memset(&prog, 0, sizeof(prog));
    prog.cb = cb;
    for (int32_t i = 0; i < count; i++) if (!items[i].is_dir) prog.total += nx_file_size(items[i].source);

    plzma_encoder enc;
    plzma_out_stream out;
    plzma_out_multi_stream mout;
    int multi = opt->volume_size > 0;
    plzma_context ctx = { &prog, NULL };
    char dir[NX_PATH_MAX], name[NX_PATH_MAX];
    snprintf(dir, sizeof(dir), "%s", output);
    char *slash = strrchr(dir, '/');
    if (slash) { snprintf(name, sizeof(name), "%s", slash + 1); *slash = 0; } else { snprintf(name, sizeof(name), "%s", output); snprintf(dir, sizeof(dir), "."); }
    if (multi) {
        if (opt->volume_size > 0xFFFFFFFFull) { nx_msg(msg, msz, "7z parts can be at most 4 GB"); return NEXARC_ERROR; }
        /* name "Photos.7z" -> parts "Photos.7z.001" ... */
        char stem[NX_PATH_MAX];
        snprintf(stem, sizeof(stem), "%s", name);
        size_t sl = strlen(stem);
        if (sl > 3 && strcasecmp(stem + sl - 3, ".7z") == 0) stem[sl - 3] = 0;
        plzma_path dp = plzma_path_create_with_utf8_string(dir);
        mout = plzma_out_multi_stream_create_with_directory_path_utf8_name_ext_format_part_size(
            &dp, stem, "7z", plzma_multi_stream_part_name_format_name_ext_00x, (plzma_size_t)opt->volume_size);
        plzma_path_release(&dp);
        if (mout.exception) { nx_msg(msg, msz, "%s", z_exc_what(mout.exception)); plzma_exception_release(mout.exception); plzma_out_multi_stream_release(&mout); return NEXARC_IO; }
        enc = plzma_encoder_create_with_multi_stream(&mout, plzma_file_type_7z, plzma_method_LZMA2, ctx);
    } else {
        plzma_path op = plzma_path_create_with_utf8_string(output);
        out = plzma_out_stream_create_with_path(&op);
        plzma_path_release(&op);
        if (out.exception) { nx_msg(msg, msz, "%s", z_exc_what(out.exception)); plzma_exception_release(out.exception); plzma_out_stream_release(&out); return NEXARC_IO; }
        enc = plzma_encoder_create(&out, plzma_file_type_7z, plzma_method_LZMA2, ctx);
    }
    if (enc.exception) {
        nx_msg(msg, msz, "%s", z_exc_what(enc.exception));
        plzma_exception_release(enc.exception);
        plzma_encoder_release(&enc);
        if (multi) plzma_out_multi_stream_release(&mout); else plzma_out_stream_release(&out);
        return NEXARC_ERROR;
    }
    plzma_encoder_set_progress_delegate_utf8_callback(&enc, z_progress_cb);
    int level = opt->level < 0 ? 0 : opt->level > 9 ? 9 : opt->level;
    plzma_encoder_set_compression_level(&enc, (uint8_t)level);
    plzma_encoder_set_should_create_solid_archive(&enc, opt->solid ? true : false);
    plzma_encoder_set_should_compress_header(&enc, true);
    plzma_encoder_set_should_compress_header_full(&enc, true);
    plzma_encoder_set_should_store_modification_time(&enc, opt->keep_dates ? true : false);
    plzma_encoder_set_should_store_creation_time(&enc, false);
    plzma_encoder_set_should_store_access_time(&enc, false);
    if (opt->password && *opt->password) {
        plzma_encoder_set_password_utf8_string(&enc, opt->password);
        plzma_encoder_set_should_encrypt_content(&enc, true);
        plzma_encoder_set_should_encrypt_header(&enc, opt->encrypt_names ? true : false);
    } else {
        plzma_encoder_set_should_encrypt_content(&enc, false);
        plzma_encoder_set_should_encrypt_header(&enc, false);
    }
    nexarc_status st = NEXARC_OK;
    for (int32_t i = 0; i < count; i++) {
        /* folders are added as entries only when empty; files carry their folder paths */
        if (items[i].is_dir) {
            int has_child = 0;
            size_t nl = strlen(items[i].name);
            for (int32_t j = 0; j < count && !has_child; j++)
                if (j != i && strncmp(items[j].name, items[i].name, nl) == 0 && items[j].name[nl] == '/') has_child = 1;
            if (has_child) continue;
        }
        plzma_path src = plzma_path_create_with_utf8_string(items[i].source);
        plzma_path arc = plzma_path_create_with_utf8_string(items[i].name);
        plzma_encoder_add_path(&enc, &src, 0, &arc);
        plzma_path_release(&src);
        plzma_path_release(&arc);
        if (enc.exception) {
            nx_msg(msg, msz, "Could not add %s: %s", items[i].name, z_exc_what(enc.exception));
            plzma_exception_release(enc.exception);
            enc.exception = NULL;
            st = NEXARC_ERROR;
            break;
        }
    }
    if (st == NEXARC_OK) {
        prog.encoder = &enc;
        z_watch_start(&prog);
        bool ok = plzma_encoder_open(&enc) && plzma_encoder_compress(&enc);
        z_watch_stop(&prog);
        if (atomic_load(&prog.cancel)) st = NEXARC_CANCELLED;
        else if (!ok) {
            nx_msg(msg, msz, "Could not write the archive: %s", z_exc_what(enc.exception));
            st = NEXARC_IO;
        }
        if (enc.exception) { plzma_exception_release(enc.exception); enc.exception = NULL; }
    }
    plzma_encoder_release(&enc);
    if (multi) {
        if (st != NEXARC_OK) {
            plzma_out_stream_array parts = plzma_out_multi_stream_streams(&mout);
            plzma_out_stream_array_release(&parts);
        }
        plzma_out_multi_stream_release(&mout);
    } else {
        plzma_out_stream_release(&out);
    }
    if (st != NEXARC_OK) {
        if (!multi) unlink(output);
        else {
            for (int k = 1; k < 100000; k++) {
                char part[NX_PATH_MAX];
                char stem[NX_PATH_MAX];
                snprintf(stem, sizeof(stem), "%s", output);
                size_t sl = strlen(stem);
                if (sl > 3 && strcasecmp(stem + sl - 3, ".7z") == 0) stem[sl - 3] = 0;
                snprintf(part, sizeof(part), "%s.7z.%03d", stem, k);
                if (unlink(part) != 0) break;
            }
        }
    } else nx_progress(cb, prog.total, prog.total, "");
    return st;
}
