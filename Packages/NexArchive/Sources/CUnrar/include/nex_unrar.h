/* Thin C wrapper over the UnRAR library for NexUtility (extract only). Data is handed to a callback;
 * the library never writes files itself. */
#ifndef NEX_UNRAR_H
#define NEX_UNRAR_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

enum {
    NEXRAR_OK = 0, NEXRAR_END = 10, NEXRAR_NO_MEMORY = 11, NEXRAR_BAD_DATA = 12, NEXRAR_BAD_ARCHIVE = 13,
    NEXRAR_UNKNOWN_FORMAT = 14, NEXRAR_EOPEN = 15, NEXRAR_ECREATE = 16, NEXRAR_ECLOSE = 17, NEXRAR_EREAD = 18,
    NEXRAR_EWRITE = 19, NEXRAR_SMALL_BUF = 20, NEXRAR_UNKNOWN = 21, NEXRAR_MISSING_PASSWORD = 22,
    NEXRAR_EREFERENCE = 23, NEXRAR_BAD_PASSWORD = 24, NEXRAR_LARGE_DICT = 25, NEXRAR_USER_LIMIT = 26,
    NEXRAR_ABORTED = 100
};

typedef struct {
    char name[4096];           /* UTF-8 */
    uint64_t size;
    uint64_t packed;
    uint32_t crc;
    int64_t mtime;
    int32_t is_dir;
    int32_t is_encrypted;
    int32_t is_symlink;        /* unix or windows symlink */
    int32_t is_hardlink;       /* hard link or file copy reference */
    char link_target[4096];    /* UTF-8 */
    int32_t split_before;      /* continued from the previous volume */
    int32_t split_after;
} nexrar_header;

/* Return non-zero to abort. */
typedef int (*nexrar_data_cb)(void *ctx, const unsigned char *data, size_t length);

typedef struct nexrar nexrar;

/* mode 0 = list, 1 = extract/test. *result gets a NEXRAR_ code. */
nexrar *nexrar_open(const char *path, int mode, const char *password, int *result);
/* NEXRAR_OK with a header, NEXRAR_END at the end, or an error code. */
int nexrar_next(nexrar *h, nexrar_header *out);
/* Skips (data_cb NULL) or decodes the current file, passing its data to data_cb. Returns a NEXRAR_ code. */
int nexrar_process(nexrar *h, nexrar_data_cb data_cb, void *ctx);
/* Name of the volume that was asked for but missing (empty when none). */
const char *nexrar_missing_volume(nexrar *h);
/* True when the library asked for a password that we did not have. */
int nexrar_password_requested(nexrar *h);
/* Archive flags: 1 = volume, 2 = has recovery record, 4 = encrypted headers, 8 = solid */
int nexrar_archive_flags(nexrar *h);
void nexrar_close(nexrar *h);

#ifdef __cplusplus
}
#endif
#endif
