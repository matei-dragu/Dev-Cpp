/* Private Win32 DLL for NSIS. NSIS owns rollback and the plan lifetime. */
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0a00
#include <windows.h>
#include <bcrypt.h>
#include <wincrypt.h>
#include <stdint.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#ifdef DEVCPP_WINLIBS_ARCHIVE
#include "WinLibsArchive.h"
#include "WinLibsPins.h"
#elif defined(DEVCPP_W64DEVKIT_ARCHIVE)
#include "W64devkitPins.h"
#endif
#if defined(DEVCPP_WINLIBS_ARCHIVE) || defined(DEVCPP_W64DEVKIT_ARCHIVE)
#define DEVCPP_ARCHIVE
#endif

typedef struct {
    WCHAR path[MAX_PATH];
    BYTE hash[32];
    DWORD size;
} Entry;

typedef struct {
    BCRYPT_ALG_HANDLE provider;
    BCRYPT_HASH_HANDLE hash;
    BYTE buffer[256 * 1024];
    int count, corrupt, missing;
#ifdef DEVCPP_ARCHIVE
    WCHAR root[MAX_PATH];
    BOOL existing;
#ifdef DEVCPP_W64DEVKIT_ARCHIVE
    Entry **requested;
#else
    BYTE *requested;
#endif
#endif
    /* Damaged entries grow from the start, missing entries from the end. */
    Entry files[];
} Plan;

enum State { FAILED_READ, VALID_FILE, MISSING_FILE, DAMAGED_FILE };

static BOOL decode(const char *hex, BYTE *bytes)
{
    DWORD size = 32;
    return CryptStringToBinaryA(hex, 64, CRYPT_STRING_HEXRAW, bytes, &size, NULL, NULL)
        && size == 32;
}

/* Read once, pin the exact bytes (including every relative path) before parsing. */
static char *read_index(Plan *plan, const WCHAR *name, const char *digest)
{
    HANDLE file = CreateFileW(name, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return NULL;
    LARGE_INTEGER length;
    BYTE actual[32], expected[32];
    char *data = NULL;
    DWORD read;
    if (GetFileSizeEx(file, &length) && length.QuadPart > 0 && length.QuadPart < INT_MAX) {
        DWORD size = length.LowPart;
        data = malloc(size + 1);
        if (data && ReadFile(file, data, size, &read, NULL) && read == size &&
            strlen(digest) == 64 && decode(digest, expected) &&
            BCRYPT_SUCCESS(BCryptHashData(plan->hash, (BYTE *)data, size, 0)) &&
            BCRYPT_SUCCESS(BCryptFinishHash(plan->hash, actual, sizeof actual, 0)) &&
            !memcmp(actual, expected, sizeof actual)) {
            data[size] = '\0';
        } else {
            free(data);
            data = NULL;
        }
    }
    CloseHandle(file);
    return data;
}

static enum State check_handle(Plan *plan, HANDLE file, const Entry *entry)
{
    BY_HANDLE_FILE_INFORMATION info;
    enum State result = FAILED_READ;
    if (!GetFileInformationByHandle(file, &info) || info.nNumberOfLinks != 1 ||
        (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)))
        goto done;
    if (info.nFileSizeHigh || info.nFileSizeLow != entry->size) {
        result = DAMAGED_FILE;
        goto done;
    }
    DWORD n;
    BYTE actual[32];
    do {
        if (!ReadFile(file, plan->buffer, sizeof plan->buffer, &n, NULL)) goto done;
        if (n && !BCRYPT_SUCCESS(BCryptHashData(plan->hash, plan->buffer, n, 0))) goto done;
    } while (n == sizeof plan->buffer);
    if (BCRYPT_SUCCESS(BCryptFinishHash(plan->hash, actual, sizeof actual, 0)))
        result = memcmp(actual, entry->hash, sizeof actual) ? DAMAGED_FILE : VALID_FILE;
done:
    return result;
}

static enum State inspect(Plan *plan, const Entry *entry)
{
    HANDLE file = CreateFileW(entry->path, GENERIC_READ, FILE_SHARE_READ, NULL,
                              OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) {
        DWORD err = GetLastError();
        return (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND)
            ? MISSING_FILE : FAILED_READ;
    }
    enum State result = check_handle(plan, file, entry);
    CloseHandle(file);
    return result;
}

__declspec(dllexport) void WINAPI FreePlan(Plan *plan)
{
    if (!plan) return;
    if (plan->hash) BCryptDestroyHash(plan->hash);
    if (plan->provider) BCryptCloseAlgorithmProvider(plan->provider, 0);
#ifdef DEVCPP_ARCHIVE
    free(plan->requested);
#endif
    free(plan);
}

/* The build enforces safe, ASCII-only paths in ordinal order. Reconstruct
   paths inside the registered bundle, rejecting truncation and traversal. */
static char *parse_entry(char *line, const WCHAR *root, Entry *entry)
{
    char *end = strchr(line, '\n');
    if (!end || end - line < 68 || line[64] != '\t' || !decode(line, entry->hash)) return NULL;
    *end = '\0';
    char *path;
    entry->size = strtoul(line + 65, &path, 10);
    if (path == line + 65 || *path != '\t') return NULL;
    ++path;
    size_t pos = wcslen(root);
    if (!*path || pos + 1 + strlen(path) >= MAX_PATH || strpbrk(path, ":\\*?\r\t") ||
        *path == '/' || strstr(path, "//")) return NULL;
    wcscpy(entry->path, root);
    entry->path[pos++] = L'\\';
    for (const char *p = path; *p; ++p) {
        if ((p == path || p[-1] == '/') && *p == '.' &&
            (p[1] == '/' || !p[1] || (p[1] == '.' && (p[2] == '/' || !p[2])))) return NULL;
        entry->path[pos++] = *p == '/' ? L'\\' : (unsigned char)*p;
    }
    entry->path[pos] = L'\0';
    return end + 1;
}

__declspec(dllexport) Plan *WINAPI ScanBundle(const WCHAR *root, const WCHAR *index,
    const char *digest, const char *header, int count, BOOL existing, int *pending, int *corrupt)
{
    if (count < 1 || (size_t)count > (SIZE_MAX - sizeof(Plan)) / sizeof(Entry)) return NULL;
    Plan *plan = calloc(1, sizeof(Plan) + count * sizeof(Entry));
    char *data = NULL;
    if (!plan || !BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&plan->provider,
              BCRYPT_SHA256_ALGORITHM, NULL, 0)) ||
        !BCRYPT_SUCCESS(BCryptCreateHash(plan->provider, &plan->hash, NULL, 0,
              NULL, 0, BCRYPT_HASH_REUSABLE_FLAG))) goto failed;
    plan->count = count;
#ifdef DEVCPP_ARCHIVE
    if (wcslen(root) >= MAX_PATH || strcmp(digest, index_pin)) goto failed;
    plan->requested = calloc(count, sizeof *plan->requested);
    if (!plan->requested) goto failed;
    wcscpy(plan->root, root);
    plan->existing = existing;
#endif
    data = read_index(plan, index, digest);
    if (!data || strncmp(data, header, strlen(header))) goto failed;
    char *line = data + strlen(header);
    for (int i = 0; i < count; ++i) {
        Entry entry;
        line = parse_entry(line, root, &entry);
        if (!line) goto failed;
        enum State state = existing ? inspect(plan, &entry) : MISSING_FILE;
#ifdef DEVCPP_WINLIBS_ARCHIVE
        plan->requested[i] = state != VALID_FILE;
#endif
        switch (state) {
        case VALID_FILE: break;
        case MISSING_FILE: plan->files[count - ++plan->missing] = entry; break;
        case DAMAGED_FILE: plan->files[plan->corrupt++] = entry; break;
        default: goto failed;
        }
#ifdef DEVCPP_W64DEVKIT_ARCHIVE
        /* Keep the repair rows addressable in the reader's stream order. */
        if (state == MISSING_FILE) plan->requested[i] = &plan->files[count - plan->missing];
        if (state == DAMAGED_FILE) plan->requested[i] = &plan->files[plan->corrupt - 1];
#endif
    }
    if (*line) goto failed;
    free(data);
    *pending = plan->corrupt + plan->missing;
    *corrupt = plan->corrupt;
    return plan;
failed:
    free(data);
    FreePlan(plan);
    return NULL;
}

__declspec(dllexport) BOOL WINAPI DamagedPath(const Plan *plan, int row, WCHAR *path)
{
    if (!plan || row < 1 || row > plan->corrupt) return FALSE;
    wcscpy(path, plan->files[row - 1].path);
    return TRUE;
}

__declspec(dllexport) BOOL WINAPI VerifyBundle(Plan *plan)
{
    for (int i = 0; i < plan->corrupt; ++i)
        if (inspect(plan, &plan->files[i]) != VALID_FILE) return FALSE;
    for (int i = plan->count - plan->missing; i < plan->count; ++i)
        if (inspect(plan, &plan->files[i]) != VALID_FILE) return FALSE;
    return TRUE;
}

#ifdef DEVCPP_W64DEVKIT_ARCHIVE
#include "W64devkitArchive.h"
#endif

#ifdef DEVCPP_ARCHIVE
/* Hold every pinned image open without write/delete sharing through unload.
   Never search PATH, the current directory or the installed compiler tree. */
__declspec(dllexport) int WINAPI RestoreCompiler(Plan *plan, const WCHAR *source)
{
    HANDLE locks[ARRAYSIZE(images)] = {0};
    int result = -3; /* Invalid private input */
    if (!plan || !source || !*source) return result;
    DWORD attr = GetFileAttributesW(source);
    if ((attr & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != FILE_ATTRIBUTE_DIRECTORY)
        return result;
    for (size_t i = 0; i < ARRAYSIZE(images); ++i) {
        if (wcslen(source) + 1 + wcslen(images[i].name) >= MAX_PATH) goto done;
#ifdef DEVCPP_WINLIBS_ARCHIVE
        if (GetModuleHandleW(images[i].name)) goto done;
#endif
        Entry entry;
        entry.size = images[i].size;
        if (!decode(images[i].sha, entry.hash)) goto done;
        wcscpy(entry.path, source);
        wcscat(entry.path, L"\\");
        wcscat(entry.path, images[i].name);
        locks[i] = CreateFileW(entry.path, GENERIC_READ, FILE_SHARE_READ, NULL,
                              OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
        if (locks[i] == INVALID_HANDLE_VALUE || check_handle(plan, locks[i], &entry) != VALID_FILE)
            goto done;
    }
    WCHAR path[MAX_PATH];
    wcscpy(path, source);
    wcscat(path, L"\\");
    wcscat(path, images[0].name);
#ifdef DEVCPP_W64DEVKIT_ARCHIVE
    result = restore_w64devkit(plan, source, path);
#else
    HMODULE reader = LoadLibraryExW(path, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!reader) goto done;
    InstallWinLibsProc *install = (InstallWinLibsProc *)(void *)GetProcAddress(reader, "InstallWinLibs");
    if (install) result = install(source, plan->root, index_pin, x86_pin, x64_pin, map_pin,
                                  plan->requested, plan->count, plan->existing);
    FreeLibrary(reader);
#endif
done:
    for (size_t i = 0; i < ARRAYSIZE(locks); ++i)
        if (locks[i] && locks[i] != INVALID_HANDLE_VALUE) CloseHandle(locks[i]);
    return result;
}
#endif
