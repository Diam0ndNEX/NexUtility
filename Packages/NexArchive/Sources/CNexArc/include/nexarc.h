/*
 * nexarc: NexUtility's small C layer over three archive engines.
 *   libarchive  zip, tar (+gz/bz2/xz/zst/lz4), single-file gz/bz2/xz/zst/lz4, iso, cab, cpio, ar, lha, warc
 *   7-Zip       7z (incl. AES-256 and encrypted headers), via PLzmaSDK
 *   UnRAR       rar, rar5 (incl. passwords and multi-volume sets), extract only
 * The layer writes extracted files itself so every path is checked: no ".." escapes, no absolute paths,
 * no writing through symlinks, symlinks created last and only when they stay inside the destination.
 * All strings are UTF-8. Every function is synchronous and thread-safe per call; cancel with the progress
 * callback. Swift wraps this in NexArchive/Engine.
 */
#ifndef NEXARC_H
#define NEXARC_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    NEXARC_OK = 0,
    NEXARC_ERROR = 1,            /* see the message */
    NEXARC_NEED_PASSWORD = 2,    /* encrypted and no password given */
    NEXARC_BAD_PASSWORD = 3,
    NEXARC_CANCELLED = 4,
    NEXARC_UNSUPPORTED = 5,      /* not an archive we can read, or a feature the engine lacks */
    NEXARC_DAMAGED = 6,          /* data errors; some entries may still be fine (see reports) */
    NEXARC_MISSING_VOLUME = 7,   /* a part of a multi-volume set is missing (message names it) */
    NEXARC_LIMIT = 8,            /* expanded size or ratio limit hit (zip bomb guard) */
    NEXARC_IO = 9,               /* could not read or write a file */
    NEXARC_PARTIAL = 10          /* finished, but some entries failed or were skipped (see reports) */
} nexarc_status;

typedef enum {
    NEXARC_ENGINE_AUTO = 0,
    NEXARC_ENGINE_LIBARCHIVE = 1,
    NEXARC_ENGINE_7Z = 2,
    NEXARC_ENGINE_RAR = 3
} nexarc_engine;

typedef struct {
    int32_t index;               /* position in the archive, 0-based, stable for one archive */
    const char *path;            /* as stored (after charset conversion), '/' separated */
    uint64_t size;
    uint64_t packed;             /* 0 when unknown (solid blocks, streams) */
    int64_t mtime;               /* unix seconds, 0 when unknown */
    uint32_t crc;
    int32_t has_crc;
    int32_t is_dir;
    int32_t is_symlink;
    int32_t is_encrypted;
    const char *link_target;     /* symlink or hardlink target, else NULL */
    int32_t is_hardlink;
} nexarc_entry;

/* Outcome of one entry during extract/test. */
typedef enum {
    NEXARC_ENTRY_OK = 0,
    NEXARC_ENTRY_SKIPPED_EXISTS = 1,
    NEXARC_ENTRY_BLOCKED_PATH = 2,   /* "../", absolute, or through a symlink */
    NEXARC_ENTRY_SKIPPED_LINK = 3,
    NEXARC_ENTRY_DAMAGED = 4,        /* CRC or data error */
    NEXARC_ENTRY_FAILED = 5          /* could not write */
} nexarc_entry_result;

typedef struct nexarc_callbacks {
    void *ctx;
    /* List: called once per entry. Return non-zero to stop listing. */
    int (*entry)(void *ctx, const nexarc_entry *entry);
    /* Progress in bytes of uncompressed data (total may be 0 when unknown). Return non-zero to cancel. */
    int (*progress)(void *ctx, uint64_t done, uint64_t total, const char *current);
    /* Extract/test: result of one entry; out_path is the written file (NULL when nothing was written). */
    void (*report)(void *ctx, int32_t index, const char *path, nexarc_entry_result result,
                   const char *out_path, const char *message);
} nexarc_callbacks;

typedef struct {
    nexarc_engine engine;        /* AUTO = detect from content */
    const char *password;        /* NULL = none */
    const char *charset;         /* file name encoding override for old zips: "CP437", "SHIFT_JIS", "GBK", "CP1251"... NULL = auto */
} nexarc_open_options;

typedef enum { NEXARC_EXISTING_SKIP = 0, NEXARC_EXISTING_REPLACE = 1, NEXARC_EXISTING_KEEP_BOTH = 2 } nexarc_existing;

typedef struct {
    nexarc_existing existing;
    int32_t flatten;             /* drop folder structure: every file goes straight into dest */
    int32_t keep_symlinks;       /* 0 = skip symlinks; 1 = create those that stay inside dest */
    int32_t keep_dates;          /* set file modification dates from the archive */
    uint64_t max_total_bytes;    /* stop when more than this would be written (0 = no limit) */
    uint32_t max_ratio;          /* stop when written/archive-size passes this after 64 MB (0 = no limit) */
    const int32_t *indices;      /* only these entries (sorted ascending); NULL = all */
    int32_t index_count;
    const char *strip_prefix;    /* remove this leading folder from entry paths ("" or NULL = none) */
} nexarc_extract_options;

/* Detects the engine for an archive from its first bytes (and the name for split sets). */
nexarc_engine nexarc_detect(const char *path);

/* Lists entries. volumes: the archive file, or every part of a split set in order. */
nexarc_status nexarc_list(const char *const *volumes, int32_t volume_count, const nexarc_open_options *open,
                          const nexarc_callbacks *cb, char *message, size_t message_size);

/* Extracts into dest_dir (which must exist). dest_dir NULL = test only: decode everything, check CRCs,
 * write nothing. Reports every processed entry through cb->report. */
nexarc_status nexarc_extract(const char *const *volumes, int32_t volume_count, const nexarc_open_options *open,
                             const char *dest_dir, const nexarc_extract_options *options,
                             const nexarc_callbacks *cb, char *message, size_t message_size);

/* ---- Creating archives ---- */

typedef enum {
    NEXARC_FORMAT_ZIP = 0,
    NEXARC_FORMAT_7Z = 1,
    NEXARC_FORMAT_TAR = 2,
    NEXARC_FORMAT_TAR_GZ = 3,
    NEXARC_FORMAT_TAR_BZ2 = 4,
    NEXARC_FORMAT_TAR_XZ = 5,
    NEXARC_FORMAT_TAR_ZST = 6,
    NEXARC_FORMAT_TAR_LZ4 = 7,
    NEXARC_FORMAT_GZ = 8,        /* single file */
    NEXARC_FORMAT_BZ2 = 9,
    NEXARC_FORMAT_XZ = 10,
    NEXARC_FORMAT_ZST = 11,
    NEXARC_FORMAT_LZ4 = 12,
    NEXARC_FORMAT_ISO = 13
} nexarc_format;

typedef enum { NEXARC_ENCRYPT_AES256 = 0, NEXARC_ENCRYPT_ZIPCRYPTO = 1 } nexarc_zip_encryption;

typedef struct {
    const char *source;          /* file or folder on disk */
    const char *name;            /* path inside the archive ('/' separated); folders end without '/' */
    int32_t is_dir;
} nexarc_item;

typedef struct {
    nexarc_format format;
    int32_t level;               /* 0 = store ... 9 = ultra (mapped per method) */
    const char *password;        /* zip and 7z only; NULL = none */
    nexarc_zip_encryption zip_encryption;
    int32_t encrypt_names;       /* 7z: encrypt the file list too */
    int32_t solid;               /* 7z */
    int32_t threads;             /* 0 = automatic, 1 = single */
    int32_t keep_dates;          /* 0 = use the time of creation for every entry */
    uint64_t volume_size;        /* 7z only: write .7z.001, .002... of this size (0 = one file). Other
                                    formats are split afterwards with nexarc_split. */
} nexarc_create_options;

/* Writes items (files and folders, already expanded by the caller: every file and empty folder is listed)
 * to output. For 7z volumes, output is the name of the first part's stem ("Name.7z"). */
nexarc_status nexarc_create(const char *output, const nexarc_item *items, int32_t item_count,
                            const nexarc_create_options *options, const nexarc_callbacks *cb,
                            char *message, size_t message_size);

/* ---- Split and join any file ---- */

/* Splits file into "<file>.001", ".002"... in out_dir, each part_size bytes (last one smaller).
 * Returns the number of parts through parts_out. */
nexarc_status nexarc_split(const char *file, const char *out_dir, uint64_t part_size, int32_t *parts_out,
                           const nexarc_callbacks *cb, char *message, size_t message_size);

/* Joins parts in the given order into output. */
nexarc_status nexarc_join(const char *const *parts, int32_t part_count, const char *output,
                          const nexarc_callbacks *cb, char *message, size_t message_size);

/* ---- Repair ---- */

/* Rebuilds a damaged zip from its local headers (ignores a broken central directory), keeping every
 * entry that still decodes. Reports each entry. */
nexarc_status nexarc_repair_zip(const char *input, const char *output, const char *password,
                                const nexarc_callbacks *cb, char *message, size_t message_size);

/* ---- Path safety (exposed for tests) ---- */

/* Turns an entry path into a safe relative path: '\\' to '/', drops "", ".", leading '/', drive letters,
 * and control characters. Returns 0 and writes "" when the path has a ".." component or ends up empty. */
int nexarc_safe_relative_path(const char *path, char *out, size_t out_size);

const char *nexarc_status_text(nexarc_status status);

#ifdef __cplusplus
}
#endif
#endif
