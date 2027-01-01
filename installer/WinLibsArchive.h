#pragma once
#include <windows.h>

/* The caller owns both private directories. Source contains the repair index,
   the two ZIPs and the copy map. Root must not exist. Pins are ASCII hex
   from the build. A failed call never grants permission to use its output. */
typedef int (WINAPI RestoreWinLibsProc)(const WCHAR *source, const WCHAR *root,
    const char *index_sha, const char *x86_sha, const char *x64_sha, const char *map_sha);

/* Setup only. One byte per pinned index row, in original manifest order.
   NSIS has checked ownership and backed up damaged files before this call. */
typedef int (WINAPI InstallWinLibsProc)(const WCHAR *source, const WCHAR *root,
    const char *index_sha, const char *x86_sha, const char *x64_sha, const char *map_sha,
    const BYTE *pending, size_t count, BOOL existing);

enum {
    WINLIBS_RESTORED = 1,
    WINLIBS_INIT_ERROR = -1,
    WINLIBS_INVALID_INDEX = -2,
    WINLIBS_INVALID_INPUT = -3,
    WINLIBS_INVALID_ROOT = -4,
    WINLIBS_X86_ERROR = -5,
    WINLIBS_X64_ERROR = -6,
    WINLIBS_COPY_ERROR = -7
};
