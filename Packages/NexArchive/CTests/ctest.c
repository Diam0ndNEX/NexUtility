/* Local tests of the nexarc C engine. Usage: nexarc_test <fixtures dir> <generated fixtures dir> */
#define _GNU_SOURCE 1
#include "nexarc.h"
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures = 0, checks = 0;
#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; printf("  FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static const char *FX, *GEN;
static char TMP[4096];

typedef struct { int count; char names[256][512]; uint64_t sizes[256]; uint64_t packed[256]; uint32_t crc[256]; int enc[256]; int dirs; } listing;
typedef struct { int ok, skipped, blocked, links, damaged, failed; char last_msg[512]; char outs[256][1024]; int nout; } results;

static int on_entry(void *ctx, const nexarc_entry *e) {
    listing *l = ctx;
    if (l->count < 256) {
        snprintf(l->names[l->count], 512, "%s", e->path);
        l->sizes[l->count] = e->size;
        l->packed[l->count] = e->packed;
        l->crc[l->count] = e->crc;
        l->enc[l->count] = e->is_encrypted;
    }
    if (e->is_dir) l->dirs++;
    l->count++;
    return 0;
}
static void on_report(void *ctx, int32_t index, const char *path, nexarc_entry_result r, const char *out, const char *msg) {
    results *res = ctx;
    switch (r) {
    case NEXARC_ENTRY_OK: res->ok++; if (out && res->nout < 256) snprintf(res->outs[res->nout++], 1024, "%s", out); break;
    case NEXARC_ENTRY_SKIPPED_EXISTS: res->skipped++; break;
    case NEXARC_ENTRY_BLOCKED_PATH: res->blocked++; break;
    case NEXARC_ENTRY_SKIPPED_LINK: res->links++; break;
    case NEXARC_ENTRY_DAMAGED: res->damaged++; break;
    case NEXARC_ENTRY_FAILED: res->failed++; break;
    }
    if (msg) snprintf(res->last_msg, sizeof(res->last_msg), "%s: %s", path, msg);
    (void)index;
}

static nexarc_status list1(const char *path, const char *pw, const char *charset, listing *l, char *msg) {
    memset(l, 0, sizeof(*l));
    nexarc_open_options o = { NEXARC_ENGINE_AUTO, pw, charset };
    nexarc_callbacks cb = { l, on_entry, NULL, NULL };
    const char *v[1] = { path };
    return nexarc_list(v, 1, &o, &cb, msg, 512);
}

static nexarc_status extract1(const char *const *v, int n, const char *pw, const char *dest, nexarc_extract_options *xo, results *r, char *msg) {
    memset(r, 0, sizeof(*r));
    nexarc_open_options o = { NEXARC_ENGINE_AUTO, pw, NULL };
    nexarc_callbacks cb = { r, NULL, NULL, on_report };
    nexarc_extract_options d;
    if (!xo) { memset(&d, 0, sizeof(d)); d.keep_dates = 1; xo = &d; }
    return nexarc_extract(v, n, &o, dest, xo, &cb, msg, 512);
}

static char *fx(const char *name) { static char b[8][4096]; static int i; i = (i + 1) % 8; snprintf(b[i], 4096, "%s/%s", FX, name); return b[i]; }
static char *gen(const char *name) { static char b[8][4096]; static int i; i = (i + 1) % 8; snprintf(b[i], 4096, "%s/%s", GEN, name); return b[i]; }
static char *fresh_dir(const char *name) {
    static char b[8][4096]; static int i; i = (i + 1) % 8;
    snprintf(b[i], 4096, "%s/%s", TMP, name);
    char cmd[8300]; snprintf(cmd, sizeof(cmd), "rm -rf '%s' && mkdir -p '%s'", b[i], b[i]);
    if (system(cmd) != 0) abort();
    return b[i];
}
static int exists(const char *p) { struct stat s; return lstat(p, &s) == 0; }
static char *read_all(const char *p, size_t *n) {
    FILE *f = fopen(p, "rb"); if (!f) return NULL;
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    char *b = malloc(sz + 1); *n = fread(b, 1, sz, f); b[*n] = 0; fclose(f); return b;
}
static int same_file(const char *a, const char *b) {
    size_t na, nb; char *x = read_all(a, &na), *y = read_all(b, &nb);
    int same = x && y && na == nb && memcmp(x, y, na) == 0;
    free(x); free(y); return same;
}
static int count_files(const char *dir) {
    char cmd[4300]; snprintf(cmd, sizeof(cmd), "find '%s' -type f | wc -l", dir);
    FILE *p = popen(cmd, "r"); int n = 0; if (fscanf(p, "%d", &n) != 1) n = -1; pclose(p); return n;
}

static void test_paths(void) {
    printf("paths\n");
    char out[512];
    CHECK(!nexarc_safe_relative_path("../x", out, sizeof out), "../x accepted");
    CHECK(!nexarc_safe_relative_path("a/../b", out, sizeof out), "a/../b accepted");
    CHECK(!nexarc_safe_relative_path("a\\..\\b", out, sizeof out), "backslash .. accepted");
    CHECK(nexarc_safe_relative_path("/etc/passwd", out, sizeof out) && strcmp(out, "etc/passwd") == 0, "abs -> %s", out);
    CHECK(nexarc_safe_relative_path("a/./b//c", out, sizeof out) && strcmp(out, "a/b/c") == 0, "dots -> %s", out);
    CHECK(nexarc_safe_relative_path("C:\\x\\y.txt", out, sizeof out) && strcmp(out, "x/y.txt") == 0, "drive -> %s", out);
    CHECK(nexarc_safe_relative_path("Grüße/ünï ✓.txt", out, sizeof out) && strcmp(out, "Grüße/ünï ✓.txt") == 0, "utf8 -> %s", out);
    CHECK(!nexarc_safe_relative_path("", out, sizeof out), "empty accepted");
    CHECK(!nexarc_safe_relative_path("./", out, sizeof out), "./ accepted");
}

static void test_rar(void) {
    printf("rar\n");
    listing l; results r; char msg[512];
    nexarc_status s = list1(fx("rar.rar"), NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK, "rar list %d %s", s, msg);
    CHECK(l.count >= 3, "rar entries %d", l.count);
    for (int i = 0; i < l.count && i < 10; i++) printf("    %s %llu/%llu crc=%08x\n", l.names[i], (unsigned long long)l.sizes[i], (unsigned long long)l.packed[i], l.crc[i]);
    const char *v[1] = { fx("rar.rar") };
    char *d = fresh_dir("rar");
    nexarc_extract_options xo = { 0 }; xo.keep_dates = 1; xo.keep_symlinks = 1;
    s = extract1(v, 1, NULL, d, &xo, &r, msg);
    CHECK(s == NEXARC_OK, "rar extract %d %s", s, msg);
    printf("    extracted ok=%d links=%d failed=%d damaged=%d files=%d (%s)\n", r.ok, r.links, r.failed, r.damaged, count_files(d), r.last_msg);

    s = list1(fx("rar5_compressed.rar"), NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count > 0, "rar5 list %d %s", s, msg);
    v[0] = fx("rar5_compressed.rar");
    s = extract1(v, 1, NULL, fresh_dir("rar5"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "rar5 extract %d %s", s, msg);
    s = extract1(v, 1, NULL, NULL, NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "rar5 test %d %s", s, msg);

    /* data encrypted, headers plain */
    v[0] = fx("rar_encryption_data.rar");
    s = list1(v[0], NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count > 0 && l.enc[0], "enc data list %d enc=%d %s", s, l.enc[0], msg);
    s = extract1(v, 1, NULL, fresh_dir("rarenc"), NULL, &r, msg);
    CHECK(s == NEXARC_NEED_PASSWORD, "enc no pw -> %d %s", s, msg);
    s = extract1(v, 1, "wrong", fresh_dir("rarenc"), NULL, &r, msg);
    CHECK(s == NEXARC_BAD_PASSWORD, "enc wrong pw -> %d %s", s, msg);
    char *ed = fresh_dir("rarenc");
    s = extract1(v, 1, "12345678", ed, NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "enc right pw -> %d %s ok=%d", s, msg, r.ok);
    CHECK(count_files(ed) == r.ok, "enc files %d vs %d", count_files(ed), r.ok);

    /* headers encrypted */
    v[0] = fx("rar_encryption_header.rar");
    s = list1(v[0], NULL, NULL, &l, msg);
    CHECK(s == NEXARC_NEED_PASSWORD, "enc header list no pw -> %d %s", s, msg);
    s = list1(v[0], "nope", NULL, &l, msg);
    CHECK(s == NEXARC_BAD_PASSWORD, "enc header list wrong pw -> %d %s", s, msg);
    s = list1(v[0], "12345678", NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count > 0, "enc header list pw -> %d %s n=%d", s, msg, l.count);
    s = extract1(v, 1, "12345678", fresh_dir("rarhdr"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "enc header extract -> %d %s", s, msg);

    /* rar5 encrypted file names, password "password" */
    v[0] = fx("rar5_encrypted_filenames.rar");
    s = list1(v[0], NULL, NULL, &l, msg);
    CHECK(s == NEXARC_NEED_PASSWORD, "rar5 enc names no pw -> %d %s", s, msg);
    s = extract1(v, 1, "password", fresh_dir("rar5enc"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok == 4, "rar5 enc names -> %d %s ok=%d", s, msg, r.ok);

    /* multi-volume */
    v[0] = fx("rar5_multiarchive.part01.rar");
    s = list1(v[0], NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count > 0, "multivolume list -> %d %s n=%d", s, msg, l.count);
    for (int i = 0; i < l.count && i < 10; i++) printf("    %s %llu\n", l.names[i], (unsigned long long)l.sizes[i]);
    s = extract1(v, 1, NULL, fresh_dir("rarmv"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok == l.count, "multivolume extract -> %d %s ok=%d", s, msg, r.ok);
    /* missing part */
    char *mv = fresh_dir("rarmvmissing");
    char cmd[9000];
    snprintf(cmd, sizeof cmd, "cp %s/rar5_multiarchive.part0*.rar '%s' && rm '%s/rar5_multiarchive.part05.rar'", FX, mv, mv);
    if (system(cmd) != 0) abort();
    char first[4200]; snprintf(first, sizeof first, "%s/rar5_multiarchive.part01.rar", mv);
    v[0] = first;
    s = extract1(v, 1, NULL, fresh_dir("rarmvout"), NULL, &r, msg);
    CHECK(s == NEXARC_MISSING_VOLUME && strstr(msg, "part05"), "missing volume -> %d %s", s, msg);

    /* hard link */
    v[0] = fx("rar5_hardlink.rar");
    s = list1(v[0], NULL, NULL, &l, msg);
    for (int i = 0; i < l.count; i++) printf("    %s\n", l.names[i]);
    s = extract1(v, 1, NULL, fresh_dir("rarhl"), NULL, &r, msg);
    CHECK(s == NEXARC_OK, "hardlink -> %d %s ok=%d failed=%d (%s)", s, msg, r.ok, r.failed, r.last_msg);
}

static void test_7z(void) {
    printf("7z\n");
    listing l; results r; char msg[512];
    const char *names[] = { "7zip_lzma2.7z", "7zip_ppmd.7z", "7zip_bcj2_lzma2_1.7z" };
    for (int i = 0; i < 3; i++) {
        nexarc_status s = list1(fx(names[i]), NULL, NULL, &l, msg);
        CHECK(s == NEXARC_OK && l.count > 0, "%s list %d %s", names[i], s, msg);
        const char *v[1] = { fx(names[i]) };
        char *d = fresh_dir("7z");
        s = extract1(v, 1, NULL, d, NULL, &r, msg);
        CHECK(s == NEXARC_OK && r.ok >= l.count - l.dirs, "%s extract %d %s ok=%d n=%d", names[i], s, msg, r.ok, l.count);
        s = extract1(v, 1, NULL, NULL, NULL, &r, msg);
        CHECK(s == NEXARC_OK, "%s test %d %s", names[i], s, msg);
    }
    const char *v[1] = { fx("7zip_encryption_header.7z") };
    nexarc_status s = list1(v[0], NULL, NULL, &l, msg);
    CHECK(s == NEXARC_NEED_PASSWORD, "7z enc header no pw -> %d %s", s, msg);
    s = list1(v[0], "bad", NULL, &l, msg);
    CHECK(s == NEXARC_BAD_PASSWORD, "7z enc header wrong -> %d %s", s, msg);
    s = list1(v[0], "12345678", NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count > 0, "7z enc header right -> %d %s", s, msg);
    s = extract1(v, 1, "12345678", fresh_dir("7zenc"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "7z enc extract -> %d %s", s, msg);
}

static void test_zip_passwords(void) {
    printf("zip passwords\n");
    listing l; results r; char msg[512];
    const char *v[1] = { fx("zip_winzip_aes256.zip") };
    nexarc_status s = list1(v[0], NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count > 0 && l.enc[0], "aes list %d enc=%d %s", s, l.enc[0], msg);
    CHECK(l.packed[0] > 0 && l.crc[0] != 0 || l.enc[0], "aes packed=%llu crc=%x", (unsigned long long)l.packed[0], l.crc[0]);
    s = extract1(v, 1, NULL, fresh_dir("aes"), NULL, &r, msg);
    CHECK(s == NEXARC_NEED_PASSWORD, "aes no pw -> %d %s", s, msg);
    s = extract1(v, 1, "nope", fresh_dir("aes"), NULL, &r, msg);
    CHECK(s == NEXARC_BAD_PASSWORD, "aes wrong -> %d %s", s, msg);
    s = extract1(v, 1, "password", fresh_dir("aes"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "aes right -> %d %s", s, msg);
    v[0] = fx("zip_traditional_encryption_data.zip");
    s = extract1(v, 1, "bad", fresh_dir("zc"), NULL, &r, msg);
    CHECK(s == NEXARC_BAD_PASSWORD, "zipcrypto wrong -> %d %s", s, msg);
    s = extract1(v, 1, "12345678", fresh_dir("zc"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "zipcrypto right -> %d %s", s, msg);
    v[0] = fx("zip_lzma.zipx");
    s = extract1(v, 1, NULL, fresh_dir("zipx"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok > 0, "zipx lzma -> %d %s", s, msg);
}

static void make_tree(const char *root) {
    char cmd[9000];
    snprintf(cmd, sizeof cmd,
        "mkdir -p '%s/Grüße/Unter Ordner' '%s/Leer' && printf 'hello' > '%s/a.txt' && "
        "head -c 3000000 /dev/urandom > '%s/Grüße/random ✓.bin' && "
        "yes 'compressible line' | head -c 2000000 > '%s/Grüße/Unter Ordner/text.log' && : > '%s/empty.dat'",
        root, root, root, root, root, root);
    if (system(cmd) != 0) abort();
}

static int collect(const char *root, const char *rel, nexarc_item *items, int n, char names[][512], char srcs[][1024]) {
    char path[2048]; snprintf(path, sizeof path, "%s%s%s", root, rel[0] ? "/" : "", rel);
    DIR *d = opendir(path); struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        snprintf(names[n], 512, "%s%s%s", rel, rel[0] ? "/" : "", e->d_name);
        snprintf(srcs[n], 1024, "%s/%s", root, names[n]);
        struct stat st; lstat(srcs[n], &st);
        items[n].source = srcs[n]; items[n].name = names[n]; items[n].is_dir = S_ISDIR(st.st_mode);
        n++;
        if (S_ISDIR(st.st_mode)) { char sub[512]; snprintf(sub, 512, "%s", names[n - 1]); n = collect(root, sub, items, n, names, srcs); }
    }
    closedir(d);
    return n;
}

static void test_roundtrip(void) {
    printf("round trip\n");
    char src[4096]; snprintf(src, sizeof src, "%s", fresh_dir("src"));
    make_tree(src);
    static nexarc_item items[64]; static char names[64][512]; static char srcs[64][1024];
    int n = collect(src, "", items, 0, names, srcs);
    struct { nexarc_format f; const char *ext; const char *pw; int names_enc; uint64_t vol; } cases[] = {
        { NEXARC_FORMAT_ZIP, "zip", NULL, 0, 0 }, { NEXARC_FORMAT_ZIP, "aes.zip", "sécret ✓", 0, 0 },
        { NEXARC_FORMAT_7Z, "7z", NULL, 0, 0 }, { NEXARC_FORMAT_7Z, "enc.7z", "pässwort", 1, 0 },
        { NEXARC_FORMAT_7Z, "vol.7z", NULL, 0, 1000000 },
        { NEXARC_FORMAT_TAR, "tar", NULL, 0, 0 }, { NEXARC_FORMAT_TAR_GZ, "tar.gz", NULL, 0, 0 },
        { NEXARC_FORMAT_TAR_BZ2, "tar.bz2", NULL, 0, 0 }, { NEXARC_FORMAT_TAR_XZ, "tar.xz", NULL, 0, 0 },
        { NEXARC_FORMAT_TAR_ZST, "tar.zst", NULL, 0, 0 }, { NEXARC_FORMAT_TAR_LZ4, "tar.lz4", NULL, 0, 0 },
        { NEXARC_FORMAT_ISO, "iso", NULL, 0, 0 },
    };
    char outdir[4096]; snprintf(outdir, sizeof outdir, "%s", fresh_dir("created"));
    for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); c++) {
        char out[4200]; snprintf(out, sizeof out, "%s/test.%s", outdir, cases[c].ext);
        nexarc_create_options o; memset(&o, 0, sizeof o);
        o.format = cases[c].f; o.level = 5; o.password = cases[c].pw; o.encrypt_names = cases[c].names_enc; o.solid = 1; o.keep_dates = 1; o.volume_size = cases[c].vol;
        char msg[512]; msg[0] = 0;
        nexarc_status s = nexarc_create(out, items, n, &o, NULL, msg, sizeof msg);
        CHECK(s == NEXARC_OK, "create %s -> %d %s", cases[c].ext, s, msg);
        if (s != NEXARC_OK) continue;
        const char *vols[64]; int nv = 1; char volnames[64][4200];
        if (cases[c].vol) {
            nv = 0;
            for (int k = 1; k < 64; k++) { snprintf(volnames[nv], 4200, "%s/test.vol.7z.%03d", outdir, k); if (!exists(volnames[nv])) break; vols[nv] = volnames[nv]; nv++; }
            CHECK(nv >= 3, "7z volumes %d", nv);
        } else vols[0] = out;
        listing l; memset(&l, 0, sizeof l);
        nexarc_open_options oo = { NEXARC_ENGINE_AUTO, cases[c].pw, NULL };
        nexarc_callbacks lcb = { &l, on_entry, NULL, NULL };
        s = nexarc_list(vols, nv, &oo, &lcb, msg, sizeof msg);
        CHECK(s == NEXARC_OK, "list %s -> %d %s", cases[c].ext, s, msg);
        if (cases[c].pw) {
            listing l2; char m2[512]; nexarc_status s2;
            const char *v1[1] = { vols[0] }; results rr;
            s2 = extract1(v1, 1, NULL, fresh_dir("nopw"), NULL, &rr, m2);
            CHECK(s2 == NEXARC_NEED_PASSWORD, "%s without password -> %d %s", cases[c].ext, s2, m2);
            s2 = extract1(v1, 1, "wrong", fresh_dir("nopw"), NULL, &rr, m2);
            CHECK(s2 == NEXARC_BAD_PASSWORD, "%s wrong password -> %d %s", cases[c].ext, s2, m2);
            if (cases[c].names_enc) { s2 = list1(vols[0], NULL, NULL, &l2, m2); CHECK(s2 == NEXARC_NEED_PASSWORD, "names hidden -> %d", s2); }
        }
        char *dest = fresh_dir("rt");
        results r; char m3[512];
        s = extract1(vols, nv, cases[c].pw, dest, NULL, &r, m3);
        CHECK(s == NEXARC_OK, "extract %s -> %d %s (%s)", cases[c].ext, s, m3, r.last_msg);
        int files = 0, same = 0;
        for (int i = 0; i < n; i++) {
            if (items[i].is_dir) continue;
            files++;
            char a[4200]; snprintf(a, sizeof a, "%s/%s", dest, items[i].name);
            /* iso9660 keeps names via Rock Ridge/Joliet */
            if (same_file(items[i].source, a)) same++;
            else printf("    differs or missing: %s\n", a);
        }
        CHECK(same == files, "%s: %d of %d files identical", cases[c].ext, same, files);
        char empty[4200]; snprintf(empty, sizeof empty, "%s/Leer", dest);
        CHECK(exists(empty), "%s: empty folder kept", cases[c].ext);
        printf("    %-8s ok (%d entries)\n", cases[c].ext, l.count);
    }
    /* single-file formats */
    const char *one = items[0].is_dir ? NULL : items[0].source;
    char srcfile[4200]; snprintf(srcfile, sizeof srcfile, "%s/Grüße/Unter Ordner/text.log", src);
    nexarc_item single = { srcfile, "text.log", 0 };
    struct { nexarc_format f; const char *ext; } sf[] = { { NEXARC_FORMAT_GZ, "gz" }, { NEXARC_FORMAT_BZ2, "bz2" }, { NEXARC_FORMAT_XZ, "xz" }, { NEXARC_FORMAT_ZST, "zst" }, { NEXARC_FORMAT_LZ4, "lz4" } };
    (void)one;
    for (size_t c = 0; c < 5; c++) {
        char out[4200]; snprintf(out, sizeof out, "%s/text.log.%s", outdir, sf[c].ext);
        nexarc_create_options o; memset(&o, 0, sizeof o); o.format = sf[c].f; o.level = 6;
        char msg[512];
        nexarc_status s = nexarc_create(out, &single, 1, &o, NULL, msg, sizeof msg);
        CHECK(s == NEXARC_OK, "create %s -> %d %s", sf[c].ext, s, msg);
        listing l; s = list1(out, NULL, NULL, &l, msg);
        CHECK(s == NEXARC_OK && l.count == 1 && strcmp(l.names[0], "text.log") == 0, "list %s -> %d n=%d name=%s %s", sf[c].ext, s, l.count, l.names[0], msg);
        const char *v[1] = { out }; results r; char *dest = fresh_dir("single");
        s = extract1(v, 1, NULL, dest, NULL, &r, msg);
        char a[4200]; snprintf(a, sizeof a, "%s/text.log", dest);
        CHECK(s == NEXARC_OK && same_file(srcfile, a), "single %s -> %d %s", sf[c].ext, s, msg);
    }
    nexarc_create_options o; memset(&o, 0, sizeof o); o.format = NEXARC_FORMAT_GZ;
    char msg[512];
    char out[4200]; snprintf(out, sizeof out, "%s/two.gz", outdir);
    CHECK(nexarc_create(out, items, 2, &o, NULL, msg, sizeof msg) == NEXARC_UNSUPPORTED, "gz with two files refused");
}

static void test_safety(void) {
    printf("safety\n");
    results r; char msg[512];
    char *dest = fresh_dir("trav/dest");
    const char *v[1] = { gen("traversal.zip") };
    nexarc_status s = extract1(v, 1, NULL, dest, NULL, &r, msg);
    printf("    traversal: status=%d ok=%d blocked=%d\n", s, r.ok, r.blocked);
    CHECK(r.blocked == 2, "two traversal entries blocked (got %d)", r.blocked);
    char p[4300];
    snprintf(p, sizeof p, "%s/../evil.txt", dest); CHECK(!exists(p), "evil written outside");
    snprintf(p, sizeof p, "%s/../escape.txt", dest); CHECK(!exists(p), "escape written outside");
    snprintf(p, sizeof p, "%s/abs.txt", dest); CHECK(exists(p), "absolute path made relative");
    snprintf(p, sizeof p, "%s/good/fine.txt", dest); CHECK(exists(p), "good file");
    CHECK(s == NEXARC_PARTIAL, "traversal status %d", s);

    unlink("/tmp/pwned.txt");
    dest = fresh_dir("links/dest");
    v[0] = gen("links.tar");
    nexarc_extract_options xo; memset(&xo, 0, sizeof xo); xo.keep_symlinks = 1;
    s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    printf("    links: status=%d ok=%d blocked=%d links=%d failed=%d (%s)\n", s, r.ok, r.blocked, r.links, r.failed, r.last_msg);
    CHECK(!exists("/tmp/pwned.txt"), "file written through a symlink");
    snprintf(p, sizeof p, "%s/dir/inside", dest); CHECK(exists(p), "inside link created");
    snprintf(p, sizeof p, "%s/outside", dest);
    struct stat st; CHECK(lstat(p, &st) != 0 || !S_ISLNK(st.st_mode), "outside link created");
    snprintf(p, sizeof p, "%s/up", dest); CHECK(!exists(p), "up link created");
    snprintf(p, sizeof p, "%s/dir/hard.txt", dest);
    char q[4300]; snprintf(q, sizeof q, "%s/dir/real.txt", dest);
    CHECK(same_file(p, q), "hard link copied");

    /* zip bomb */
    dest = fresh_dir("bomb");
    v[0] = gen("bomb.zip");
    memset(&xo, 0, sizeof xo); xo.max_ratio = 100;
    s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    CHECK(s == NEXARC_LIMIT, "bomb ratio -> %d %s", s, msg);
    CHECK(count_files(dest) == 0, "bomb left files");
    memset(&xo, 0, sizeof xo); xo.max_total_bytes = 10 << 20;
    s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    CHECK(s == NEXARC_LIMIT, "bomb size -> %d %s", s, msg);
}

static void test_misc(void) {
    printf("misc\n");
    listing l; results r; char msg[512];
    nexarc_status s = list1(gen("cp437.zip"), NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK && strcmp(l.names[0], "café.txt") == 0, "cp437 name '%s' %d %s", l.names[0], s, msg);
    s = list1(gen("sjis.zip"), NULL, "SHIFT_JIS", &l, msg);
    CHECK(s == NEXARC_OK && strcmp(l.names[0], "日本.txt") == 0, "shift-jis override '%s' %d %s", l.names[0], s, msg);
    s = list1(gen("plain.txt"), NULL, NULL, &l, msg);
    CHECK(s == NEXARC_UNSUPPORTED, "plain text -> %d %s n=%d", s, msg, l.count);
    s = list1(gen("does-not-exist.zip"), NULL, NULL, &l, msg);
    CHECK(s == NEXARC_IO, "missing file -> %d %s", s, msg);

    /* integrity test reports the damaged entry */
    const char *v[1] = { gen("crc.zip") };
    s = extract1(v, 1, NULL, NULL, NULL, &r, msg);
    CHECK(s == NEXARC_PARTIAL && r.ok == 2 && r.damaged == 1, "crc test -> %d ok=%d damaged=%d %s", s, r.ok, r.damaged, r.last_msg);
    char *dest = fresh_dir("crc");
    s = extract1(v, 1, NULL, dest, NULL, &r, msg);
    CHECK(s == NEXARC_PARTIAL && count_files(dest) == 2, "crc extract -> %d files=%d", s, count_files(dest));

    /* existing files */
    v[0] = gen("full.zip");
    dest = fresh_dir("exist");
    nexarc_extract_options xo; memset(&xo, 0, sizeof xo);
    extract1(v, 1, NULL, dest, &xo, &r, msg);
    xo.existing = NEXARC_EXISTING_SKIP; s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    CHECK(s == NEXARC_OK && r.skipped == 5 && count_files(dest) == 5, "skip -> %d skipped=%d", s, r.skipped);
    xo.existing = NEXARC_EXISTING_KEEP_BOTH; s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    CHECK(s == NEXARC_OK && count_files(dest) == 10, "keep both -> files=%d", count_files(dest));
    xo.existing = NEXARC_EXISTING_REPLACE; s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    CHECK(s == NEXARC_OK && count_files(dest) == 10 && r.ok == 5, "replace -> files=%d", count_files(dest));
    /* selection + flatten */
    dest = fresh_dir("sel");
    int32_t idx[2] = { 1, 3 };
    memset(&xo, 0, sizeof xo); xo.indices = idx; xo.index_count = 2;
    s = extract1(v, 1, NULL, dest, &xo, &r, msg);
    CHECK(s == NEXARC_OK && count_files(dest) == 2, "selection -> files=%d", count_files(dest));

    /* repair */
    char out[4200]; snprintf(out, sizeof out, "%s/repaired.zip", TMP); unlink(out);
    results rr; memset(&rr, 0, sizeof rr);
    nexarc_callbacks cb = { &rr, NULL, NULL, on_report };
    s = nexarc_repair_zip(gen("broken_cd.zip"), out, NULL, &cb, msg, sizeof msg);
    CHECK((s == NEXARC_OK || s == NEXARC_PARTIAL) && rr.ok == 5, "repair -> %d ok=%d %s", s, rr.ok, msg);
    s = list1(out, NULL, NULL, &l, msg);
    CHECK(s == NEXARC_OK && l.count == 5, "repaired lists %d", l.count);

    /* split and join */
    char big[4200]; snprintf(big, sizeof big, "%s/big.bin", TMP);
    char cmd[8500]; snprintf(cmd, sizeof cmd, "head -c 2500000 /dev/urandom > '%s'", big); if (system(cmd)) abort();
    char *parts = fresh_dir("parts");
    int32_t np = 0;
    s = nexarc_split(big, parts, 1000000, &np, NULL, msg, sizeof msg);
    CHECK(s == NEXARC_OK && np == 3, "split -> %d parts=%d %s", s, np, msg);
    char p1[4300], p2[4300], p3[4300]; snprintf(p1, sizeof p1, "%s/big.bin.001", parts); snprintf(p2, sizeof p2, "%s/big.bin.002", parts); snprintf(p3, sizeof p3, "%s/big.bin.003", parts);
    const char *pv[3] = { p1, p2, p3 };
    char joined[4200]; snprintf(joined, sizeof joined, "%s/joined.bin", parts);
    s = nexarc_join(pv, 3, joined, NULL, msg, sizeof msg);
    CHECK(s == NEXARC_OK && same_file(big, joined), "join -> %d", s);
    unlink(p2);
    s = nexarc_join(pv, 3, joined, NULL, msg, sizeof msg);
    CHECK(s == NEXARC_MISSING_VOLUME, "join missing part -> %d %s", s, msg);
    /* split zip as .001 parts and read them as one archive */
    char *zparts = fresh_dir("zparts");
    s = nexarc_split(gen("full.zip"), zparts, 1024, &np, NULL, msg, sizeof msg);
    const char *zv[64]; char zn[64][4300];
    for (int i = 0; i < np && i < 64; i++) { snprintf(zn[i], 4300, "%s/full.zip.%03d", zparts, i + 1); zv[i] = zn[i]; }
    nexarc_open_options oo = { NEXARC_ENGINE_AUTO, NULL, NULL };
    memset(&l, 0, sizeof l);
    nexarc_callbacks lcb = { &l, on_entry, NULL, NULL };
    s = nexarc_list(zv, np, &oo, &lcb, msg, sizeof msg);
    CHECK(s == NEXARC_OK && l.count == 5, "split zip list -> %d n=%d %s", s, l.count, msg);
    s = extract1(zv, np, NULL, fresh_dir("zpout"), NULL, &r, msg);
    CHECK(s == NEXARC_OK && r.ok == 5, "split zip extract -> %d ok=%d %s", s, r.ok, msg);
}

static int cancel_after(void *ctx, uint64_t done, uint64_t total, const char *cur) { (void)total; (void)cur; return done > *(uint64_t *)ctx; }
static void test_cancel(void) {
    printf("cancel\n");
    uint64_t limit = 1;
    nexarc_callbacks cb = { &limit, NULL, cancel_after, NULL };
    char msg[512];
    const char *v[1] = { gen("bomb.zip") };
    nexarc_open_options oo = { NEXARC_ENGINE_AUTO, NULL, NULL };
    char *dest = fresh_dir("cancel");
    nexarc_status s = nexarc_extract(v, 1, &oo, dest, NULL, &cb, msg, sizeof msg);
    CHECK(s == NEXARC_CANCELLED, "cancel zip -> %d", s);
    CHECK(count_files(dest) == 0, "cancel left %d files", count_files(dest));
    /* 7z: create a big one and cancel extraction */
    char big[4200]; snprintf(big, sizeof big, "%s/z.bin", TMP);
    char cmd[8500]; snprintf(cmd, sizeof cmd, "head -c 30000000 /dev/urandom > '%s'", big); if (system(cmd)) abort();
    nexarc_item it = { big, "z.bin", 0 };
    nexarc_create_options o; memset(&o, 0, sizeof o); o.format = NEXARC_FORMAT_7Z; o.level = 1;
    char out[4200]; snprintf(out, sizeof out, "%s/z.7z", TMP); unlink(out);
    s = nexarc_create(out, &it, 1, &o, NULL, msg, sizeof msg);
    CHECK(s == NEXARC_OK, "7z big create %d %s", s, msg);
    limit = 1000;
    v[0] = out;
    dest = fresh_dir("cancel7z");
    s = nexarc_extract(v, 1, &oo, dest, NULL, &cb, msg, sizeof msg);
    CHECK(s == NEXARC_CANCELLED, "cancel 7z -> %d %s", s, msg);
    CHECK(count_files(dest) == 0, "cancel 7z left %d files", count_files(dest));
    /* cancel create */
    snprintf(out, sizeof out, "%s/z2.7z", TMP); unlink(out);
    s = nexarc_create(out, &it, 1, &o, &cb, msg, sizeof msg);
    CHECK(s == NEXARC_CANCELLED && !exists(out), "cancel 7z create -> %d exists=%d", s, exists(out));
}

int main(int argc, char **argv) {
    FX = argc > 1 ? argv[1] : "fixtures";
    GEN = argc > 2 ? argv[2] : "/tmp/nexarc-gen";
    snprintf(TMP, sizeof TMP, "/tmp/nexarc-test-%d", (int)getpid());
    mkdir(TMP, 0755);
    test_paths();
    test_rar();
    test_7z();
    test_zip_passwords();
    test_roundtrip();
    test_safety();
    test_misc();
    test_cancel();
    printf("\n%d checks, %d failed\n", checks, failures);
    char cmd[4200]; snprintf(cmd, sizeof cmd, "rm -rf '%s'", TMP); if (!failures) { int rc = system(cmd); (void)rc; }
    return failures ? 1 : 0;
}
