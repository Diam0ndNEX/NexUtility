/* Shared helpers of the nexarc engines. Not part of the public API. */
#ifndef NEXARC_PRIVATE_H
#define NEXARC_PRIVATE_H

#include "nexarc.h"
#include <stdio.h>
#include <locale.h>
#if defined(__APPLE__)
#include <xlocale.h>
#endif

#define NX_PATH_MAX 4096
#define NX_BUF_SIZE (1024 * 1024)

/* Formats the message buffer (printf style). Safe with NULL. */
void nx_msg(char *message, size_t size, const char *fmt, ...);

/* Per-call UTF-8 thread locale so engines treat names as UTF-8 whatever the process locale is. */
typedef struct { locale_t loc; locale_t old; } nx_locale;
void nx_locale_enter(nx_locale *l);
void nx_locale_leave(nx_locale *l);

/* Name conversion: returns a malloc'd UTF-8 string. charset NULL: bytes kept when valid UTF-8, else
 * decoded with fallback_charset. */
int nx_is_valid_utf8(const char *s);
char *nx_to_utf8(const char *raw, const char *charset, const char *fallback_charset);

uint64_t nx_file_size(const char *path);
uint64_t nx_volumes_size(const char *const *volumes, int32_t count);

/* ---- Output side shared by all engines ---- */

typedef struct nx_link { char *rel; char *target; int32_t index; char *entry_path; struct nx_link *next; } nx_link;

typedef struct {
    const char *dest;                       /* NULL = test mode */
    const nexarc_extract_options *opt;
    const nexarc_callbacks *cb;
    uint64_t written;                       /* bytes written (or decoded in test mode) */
    uint64_t archive_size;
    nx_link *links;
    int32_t failures;                       /* entries that did not extract */
    int32_t limit_hit;
    char *message;
    size_t message_size;
} nx_out;

void nx_out_init(nx_out *o, const char *dest, const nexarc_extract_options *opt, const nexarc_callbacks *cb,
                 uint64_t archive_size, char *message, size_t message_size);
/* True when the entry index is selected (opt->indices sorted ascending). */
int nx_selected(const nx_out *o, int32_t index);

/* Resolves where an entry goes. Returns NEXARC_ENTRY_OK and fills full (absolute) and rel, or a result to
 * report. For directories it also creates them. For files it creates parent folders and applies the
 * existing-file rule (skip / keep both); "replace" happens at commit time. *skip_flatten_dir is set for
 * folders when flattening (nothing to do). */
nexarc_entry_result nx_prepare(nx_out *o, const char *entry_path, int is_dir, char *full, size_t full_size,
                               char *rel, size_t rel_size, const char **why);

/* Writing one file: open a temp file next to the final name, write, then commit (rename). */
typedef struct { int fd; char tmp[NX_PATH_MAX]; char final_path[NX_PATH_MAX]; } nx_file;
int nx_file_open(nx_file *f, const char *final_path);
/* Returns 0 ok, -1 write error, -2 limit hit. Counts into o->written. */
int nx_file_write(nx_out *o, nx_file *f, const void *buf, size_t len);
/* Moves the temp file into place (replacing per rule). mtime 0 = leave. Returns 0 on success. */
int nx_file_commit(nx_out *o, nx_file *f, int64_t mtime);
void nx_file_abort(nx_file *f);
/* Counts bytes in test mode (and applies the same limits). Returns 0 or -2 on limit. */
int nx_count(nx_out *o, size_t len);

/* Remembers a symlink to create at the end (only when keep_symlinks). */
void nx_defer_link(nx_out *o, int32_t index, const char *entry_path, const char *rel, const char *target);
/* Creates the deferred links that stay inside dest; reports each. Frees the list. */
void nx_finish_links(nx_out *o);

void nx_report(const nx_out *o, int32_t index, const char *path, nexarc_entry_result r, const char *out_path,
               const char *message);
int nx_progress(const nexarc_callbacks *cb, uint64_t done, uint64_t total, const char *current);

/* Copies a file (used for hard links). Returns 0 on success. */
int nx_copy_file(nx_out *o, const char *from, nx_file *to);

/* ---- Engines ---- */
nexarc_status nx_la_list(const char *const *v, int32_t n, const nexarc_open_options *open, const nexarc_callbacks *cb,
                         char *msg, size_t msz);
nexarc_status nx_la_extract(const char *const *v, int32_t n, const nexarc_open_options *open, nx_out *o);
nexarc_status nx_la_create(const char *output, const nexarc_item *items, int32_t count, const nexarc_create_options *opt,
                           const nexarc_callbacks *cb, char *msg, size_t msz);

nexarc_status nx_7z_list(const char *const *v, int32_t n, const nexarc_open_options *open, const nexarc_callbacks *cb,
                         char *msg, size_t msz);
nexarc_status nx_7z_extract(const char *const *v, int32_t n, const nexarc_open_options *open, nx_out *o);
nexarc_status nx_7z_create(const char *output, const nexarc_item *items, int32_t count, const nexarc_create_options *opt,
                           const nexarc_callbacks *cb, char *msg, size_t msz);

nexarc_status nx_rar_list(const char *const *v, int32_t n, const nexarc_open_options *open, const nexarc_callbacks *cb,
                          char *msg, size_t msz);
nexarc_status nx_rar_extract(const char *const *v, int32_t n, const nexarc_open_options *open, nx_out *o);

#endif
