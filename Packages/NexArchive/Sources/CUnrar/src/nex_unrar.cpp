// NexUtility wrapper around the UnRAR DLL interface (dll.cpp). See include/nex_unrar.h.
#include "rar.hpp"
#include "../include/nex_unrar.h"

struct nexrar {
  HANDLE h;
  char password[512];
  int password_given;
  int password_requested;
  char missing[4096];
  nexrar_data_cb cb;
  void *ctx;
  int aborted;
  int flags;
  wchar_t redir[4096];
};

static int CALLBACK nexrar_callback(UINT msg, LPARAM user, LPARAM p1, LPARAM p2) {
  nexrar *r = (nexrar *)user;
  switch (msg) {
    case UCM_CHANGEVOLUMEW:
      if (p2 == RAR_VOL_ASK) {
        WideToUtf((const wchar *)p1, r->missing, sizeof(r->missing));
        return -1;
      }
      return 1;
    case UCM_CHANGEVOLUME:
      if (p2 == RAR_VOL_ASK) {
        if (!r->missing[0]) strncpyz(r->missing, (const char *)p1, sizeof(r->missing));
        return -1;
      }
      return 1;
    case UCM_PROCESSDATA:
      if (r->cb && r->cb(r->ctx, (const unsigned char *)p1, (size_t)p2) != 0) {
        r->aborted = 1;
        return -1;
      }
      return 1;
    case UCM_NEEDPASSWORDW:
      if (r->password[0] && !r->password_given) {
        r->password_given = 1;
        UtfToWide(r->password, (wchar *)p1, (size_t)p2);
        return 1;
      }
      r->password_requested = 1;
      return -1;
    case UCM_NEEDPASSWORD:
      if (r->password[0] && !r->password_given) {
        r->password_given = 1;
        strncpyz((char *)p1, r->password, (size_t)p2);
        return 1;
      }
      r->password_requested = 1;
      return -1;
    case UCM_LARGEDICT:
      // p1 = needed dictionary (KB), p2 = default maximum (KB). Allow up to 4 GB: the devices have 12 GB.
      return (uint64)p1 <= 4ull * 1024 * 1024 ? 1 : 0;
  }
  return 0;
}

nexrar *nexrar_open(const char *path, int mode, const char *password, int *result) {
  nexrar *r = (nexrar *)calloc(1, sizeof(nexrar));
  if (r == NULL) { *result = NEXRAR_NO_MEMORY; return NULL; }
  if (password != NULL) strncpyz(r->password, password, sizeof(r->password));
  RAROpenArchiveDataEx d;
  memset(&d, 0, sizeof(d));
  d.ArcName = (char *)path;
  d.OpenMode = mode == 0 ? RAR_OM_LIST : RAR_OM_EXTRACT;
  d.Callback = nexrar_callback;
  d.UserData = (LPARAM)r;
  r->h = RAROpenArchiveEx(&d);
  if (r->h == NULL || d.OpenResult != ERAR_SUCCESS) {
    *result = d.OpenResult != ERAR_SUCCESS ? (int)d.OpenResult : NEXRAR_UNKNOWN;
    if (r->h != NULL) RARCloseArchive(r->h);
    free(r);
    return NULL;
  }
  if (r->password[0]) RARSetPassword(r->h, r->password);
  int f = 0;
  if (d.Flags & ROADF_VOLUME) f |= 1;
  if (d.Flags & ROADF_RECOVERY) f |= 2;
  if (d.Flags & ROADF_ENCHEADERS) f |= 4;
  if (d.Flags & ROADF_SOLID) f |= 8;
  r->flags = f;
  *result = NEXRAR_OK;
  return r;
}

int nexrar_next(nexrar *r, nexrar_header *out) {
  RARHeaderDataEx *hd = (RARHeaderDataEx *)calloc(1, sizeof(RARHeaderDataEx));
  if (hd == NULL) return NEXRAR_NO_MEMORY;
  hd->RedirName = r->redir;
  hd->RedirNameSize = ASIZE(r->redir);
  r->redir[0] = 0;
  int code = RARReadHeaderEx(r->h, hd);
  if (code != ERAR_SUCCESS) { free(hd); return code; }
  memset(out, 0, sizeof(*out));
  if (hd->FileNameEx != NULL && hd->FileNameEx[0]) WideToUtf(hd->FileNameEx, out->name, sizeof(out->name));
  else WideToUtf(hd->FileNameW, out->name, sizeof(out->name));
  out->size = ((uint64_t)hd->UnpSizeHigh << 32) | hd->UnpSize;
  out->packed = ((uint64_t)hd->PackSizeHigh << 32) | hd->PackSize;
  out->crc = hd->FileCRC;
  uint64_t ft = ((uint64_t)hd->MtimeHigh << 32) | hd->MtimeLow;
  out->mtime = ft > 116444736000000000ull ? (int64_t)(ft / 10000000ull - 11644473600ull) : 0;
  out->is_dir = (hd->Flags & RHDF_DIRECTORY) != 0;
  out->is_encrypted = (hd->Flags & RHDF_ENCRYPTED) != 0;
  out->split_before = (hd->Flags & RHDF_SPLITBEFORE) != 0;
  out->split_after = (hd->Flags & RHDF_SPLITAFTER) != 0;
  if (hd->RedirType == FSREDIR_UNIXSYMLINK || hd->RedirType == FSREDIR_WINSYMLINK || hd->RedirType == FSREDIR_JUNCTION) {
    out->is_symlink = 1;
    WideToUtf(r->redir, out->link_target, sizeof(out->link_target));
  } else if (hd->RedirType == FSREDIR_HARDLINK || hd->RedirType == FSREDIR_FILECOPY) {
    out->is_hardlink = 1;
    WideToUtf(r->redir, out->link_target, sizeof(out->link_target));
  }
  free(hd);
  return NEXRAR_OK;
}

int nexrar_process(nexrar *r, nexrar_data_cb cb, void *ctx) {
  r->cb = cb;
  r->ctx = ctx;
  r->aborted = 0;
  int code = RARProcessFile(r->h, cb != NULL ? RAR_TEST : RAR_SKIP, NULL, NULL);
  r->cb = NULL;
  r->ctx = NULL;
  if (r->aborted) return NEXRAR_ABORTED;
  return code;
}

const char *nexrar_missing_volume(nexrar *r) { return r->missing; }
int nexrar_password_requested(nexrar *r) { return r->password_requested; }
int nexrar_archive_flags(nexrar *r) { return r->flags; }

void nexrar_close(nexrar *r) {
  if (r == NULL) return;
  if (r->h != NULL) RARCloseArchive(r->h);
  memset(r->password, 0, sizeof(r->password));
  free(r);
}
