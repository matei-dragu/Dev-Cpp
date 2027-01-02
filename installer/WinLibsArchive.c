/* Native WinLibs ZIP reconstruction for fresh staging and selective setup.
   Inputs and all output names are pinned by the caller. Never use libarchive's
   disk writer or interpret the copy map as filesystem instructions. */
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0a00
#include "WinLibsArchive.h"
#include <bcrypt.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <io.h>
#include <fcntl.h>

/* WinLibs ships the libarchive 13 DLL without development headers. Only use
   the public, opaque reader API. The x86 WinLibs build uses UCRT descriptors. */
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_open_fd(struct archive *, int, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
int archive_read_data_skip(struct archive *);
intptr_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
const char *archive_entry_pathname(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
unsigned short archive_entry_filetype(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
enum { ARCHIVE_OK = 0, ARCHIVE_EOF = 1, AE_IFREG = 0100000 };

typedef struct {
    const char *name;
    BYTE digest[32];
    DWORD size;
    BOOL requested;
    const WCHAR *extra;
    enum { EXPECTED, EXTERNAL, RETAINED, MAPPED, WRITTEN } state;
} File;

typedef struct {
    BCRYPT_ALG_HANDLE provider;
    BCRYPT_HASH_HANDLE hash;
    BYTE buffer[128 * 1024];
    File *files;
    size_t count;
    const WCHAR *root;
    BOOL created;
} Restore;

static BOOL hex(const char *text, BYTE *digest)
{
    if (!text || strlen(text) != 64) return FALSE;
    for (int i = 0; i < 64; ++i) {
        char c = text[i];
        if (c >= 'A' && c <= 'F') c += 'a' - 'A';
        int v = c >= '0' && c <= '9' ? c - '0' :
                c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
        if (v < 0) return FALSE;
        if (i % 2) digest[i / 2] |= (BYTE)v;
        else digest[i / 2] = (BYTE)(v << 4);
    }
    return TRUE;
}

static BOOL finish(Restore *r, const BYTE *expected)
{
    BYTE actual[32];
    return BCRYPT_SUCCESS(BCryptFinishHash(r->hash, actual, sizeof actual, 0)) &&
           !memcmp(actual, expected, sizeof actual);
}

static HANDLE open_file(const WCHAR *path)
{
    HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    BY_HANDLE_FILE_INFORMATION info;
    if (file != INVALID_HANDLE_VALUE && (!GetFileInformationByHandle(file, &info) ||
        info.nNumberOfLinks != 1 || info.nFileSizeHigh ||
        (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)))) {
        CloseHandle(file);
        return INVALID_HANDLE_VALUE;
    }
    return file;
}

/* Keep each ZIP locked from hashing through decoding. Text inputs are small
   and parsed from the same bytes that were hashed, including line endings. */
static int pinned(Restore *r, const WCHAR *dir, const WCHAR *name, const char *sha, char **text)
{
    WCHAR path[MAX_PATH];
    BYTE expected[32];
    if (!hex(sha, expected) || wcslen(dir) + 1 + wcslen(name) >= MAX_PATH) return -1;
    wcscpy(path, dir);
    wcscat(path, L"\\");
    wcscat(path, name);
    HANDLE file = open_file(path);
    if (file == INVALID_HANDLE_VALUE) return -1;
    int fd = -1;
    DWORD size = GetFileSize(file, NULL);
    if (size == INVALID_FILE_SIZE) goto done;
    if (text && (size > 32 * 1024 * 1024 || !(*text = malloc(size + 1)))) goto done;
    for (DWORD pos = 0; pos < size;) {
        DWORD n = min(size - pos, sizeof r->buffer), got;
        BYTE *buf = text ? (BYTE *)*text + pos : r->buffer;
        if (!ReadFile(file, buf, n, &got, NULL) || got != n ||
            !BCRYPT_SUCCESS(BCryptHashData(r->hash, buf, got, 0))) goto done;
        pos += got;
    }
    if (!finish(r, expected)) goto done;
    if (text) {
        if (memchr(*text, 0, size)) goto done;
        (*text)[size] = 0;
        fd = 0;
    } else {
        if (!SetFilePointerEx(file, (LARGE_INTEGER){0}, NULL, FILE_BEGIN)) goto done;
        fd = _open_osfhandle((intptr_t)file, _O_RDONLY | _O_BINARY);
        if (fd >= 0) return fd; /* fd now owns the locked handle */
    }
done:
    CloseHandle(file);
    return fd;
}

static char *field(char **cursor, char delimiter)
{
    char *value = *cursor;
    char *end = strchr(value, delimiter);
    if (!end) return NULL;
    *cursor = end + 1;
    if (delimiter == '\n' && end != value && end[-1] == '\r') --end;
    *end = 0;
    return value;
}

static BOOL number(const char *s, uint64_t *value)
{
    if (!s || !*s) return FALSE;
    *value = 0;
    for (; *s; ++s) {
        unsigned digit = (unsigned)(*s - '0');
        if (digit > 9 || *value > (UINT64_MAX - digit) / 10) return FALSE;
        *value = *value * 10 + digit;
    }
    return TRUE;
}

static BOOL safe_name(const char *path)
{
    if (!*path || path[strspn(path, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+@/ []()-")])
        return FALSE;
    for (;;) {
        size_t len = strcspn(path, "/");
        if (!len || path[len - 1] == '.' || path[len - 1] == ' ') return FALSE;
        size_t base = strcspn(path, "./");
        while (base && path[base - 1] == ' ') --base;
        if (base == 3 && (!_strnicmp(path, "con", 3) || !_strnicmp(path, "prn", 3) ||
            !_strnicmp(path, "aux", 3) || !_strnicmp(path, "nul", 3))) return FALSE;
        if (base == 4 && path[3] >= '0' && path[3] <= '9' &&
            (!_strnicmp(path, "com", 3) || !_strnicmp(path, "lpt", 3))) return FALSE;
        if (!path[len]) return TRUE;
        path += len + 1;
    }
}

static int by_name(const void *a, const void *b)
{
    return _stricmp(((const File *)a)->name, ((const File *)b)->name);
}

static File *lookup(Restore *r, const char *name)
{
    File key = { .name = name };
    File *f = bsearch(&key, r->files, r->count, sizeof(File), by_name);
    return f && !strcmp(f->name, name) ? f : NULL;
}

/* Both font variants use the same repair index. The runtime marker and
   two GCC overrides are separate NSIS inputs, never ZIP or copy targets. */
static BOOL inventory(Restore *r, char *data, const BYTE *pending, size_t rows)
{
    const char magic[] = "DevCppRepair\t1\twinlibs-no-fonts\t";
    if (strncmp(data, magic, sizeof magic - 1)) return FALSE;
    data += sizeof magic - 1;
    char *token = field(&data, '\t');
    BYTE bundle[32];
    uint64_t count, remaining;
    if (!token || !hex(token, bundle) || !number(field(&data, '\t'), &count) ||
        count < 5 || count > 100000 || (pending && count != rows) ||
        !number(field(&data, '\n'), &remaining)) return FALSE;
    r->count = (size_t)count;
    r->files = calloc(r->count, sizeof(File));
    if (!r->files) return FALSE;
    unsigned extras = 0;
    for (size_t i = 0; i < r->count; ++i) {
        File *f = &r->files[i];
        f->requested = !pending || pending[i];
        char *hash = field(&data, '\t');
        uint64_t size;
        if (!hash || !hex(hash, f->digest) || !number(field(&data, '\t'), &size) ||
            size > UINT32_MAX || size > remaining) return FALSE;
        remaining -= size;
        f->size = (DWORD)size;
        f->name = field(&data, '\n');
        if (!f->name || !safe_name(f->name) || wcslen(r->root) + 1 + strlen(f->name) >= MAX_PATH ||
            (i && strcmp(r->files[i - 1].name, f->name) >= 0)) return FALSE;
        unsigned extra = 0;
        if (!strcmp(f->name, "default-runtime.txt")) extra = 1;
        else {
            BOOL x86 = !strncmp(f->name, "ucrt/x86/", 9);
            if (!x86 && strncmp(f->name, "ucrt/x64/", 9)) return FALSE;
            const char *tail = strrchr(f->name, '/');
            if (!strncmp(f->name + 9, "lib/gcc/", 8) && !strcmp(tail, "/specs"))
                extra = x86 ? 2 : 4;
        }
        if (extra & extras) return FALSE;
        if (extra) {
            f->state = EXTERNAL;
            f->extra = extra == 1 ? L"default-runtime.txt" : extra == 2 ? L"x86.specs" : L"x64.specs";
        }
        extras |= extra;
    }
    if (*data || remaining || extras != 7) return FALSE;
    qsort(r->files, r->count, sizeof(File), by_name);
    for (size_t i = 1; i < r->count; ++i)
        if (!by_name(r->files + i - 1, r->files + i)) return FALSE;
    return TRUE;
}

/* Validate every existing parent, including the path to the private root.
   Inside that newly created root, create only inventory directories. */
static BOOL parents(WCHAR *path, size_t start, BOOL create)
{
    for (WCHAR *p = path + start; *p; ++p) {
        if (*p != L'\\') continue;
        *p = 0;
        DWORD attr = GetFileAttributesW(path);
        if (create && attr == INVALID_FILE_ATTRIBUTES && GetLastError() == ERROR_FILE_NOT_FOUND &&
            CreateDirectoryW(path, NULL)) attr = GetFileAttributesW(path);
        *p = L'\\';
        if ((attr & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != FILE_ATTRIBUTE_DIRECTORY)
            return FALSE;
    }
    return TRUE;
}

static BOOL prepare_root(Restore *r, BOOL existing)
{
    WCHAR path[MAX_PATH];
    DWORD len = GetFullPathNameW(r->root, MAX_PATH, path, NULL);
    if (len <= 3 || len >= MAX_PATH || path[1] != L':' || path[2] != L'\\' ||
        path[len - 1] == L'\\' || wcscmp(path, r->root) || !parents(path, 3, FALSE)) return FALSE;
    r->created = CreateDirectoryW(path, NULL);
    if (r->created) return TRUE;
    if (!existing || GetLastError() != ERROR_ALREADY_EXISTS) return FALSE;
    return (GetFileAttributesW(path) & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
           == FILE_ATTRIBUTE_DIRECTORY;
}

static void filename(const Restore *r, const File *f, WCHAR *path)
{
    wcscpy(path, r->root);
    WCHAR *p = path + wcslen(path);
    *p++ = L'\\';
    for (const char *s = f->name; *s; ++s) *p++ = *s == '/' ? L'\\' : (WCHAR)(unsigned char)*s;
    *p = 0;
}

/* CREATE_NEW never replaces a healthy file. Rehash even a scanned source
   when restoring a missing duplicate. Never create a hard link. */
static BOOL write_file(Restore *r, File *out, struct archive *zip, const WCHAR *source)
{
    WCHAR path[MAX_PATH];
    HANDLE src = INVALID_HANDLE_VALUE;
    filename(r, out, path);
    if (!parents(path, wcslen(r->root), TRUE)) return FALSE;
    HANDLE dest = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (dest == INVALID_HANDLE_VALUE) return FALSE;
    BOOL ok = FALSE;
    if (source) {
        src = open_file(source);
        if (src == INVALID_HANDLE_VALUE) goto done;
    }
    DWORD left = out->size;
    for (;;) {
        DWORD n, written;
        if (zip) {
            intptr_t got = archive_read_data(zip, r->buffer, sizeof r->buffer);
            if (got < 0) goto done;
            n = (DWORD)got;
        } else if (!ReadFile(src, r->buffer, sizeof r->buffer, &n, NULL)) goto done;
        if (!n) break;
        if (n > left || !BCRYPT_SUCCESS(BCryptHashData(r->hash, r->buffer, n, 0)) ||
            !WriteFile(dest, r->buffer, n, &written, NULL) || written != n) goto done;
        left -= n;
    }
    ok = !left && finish(r, out->digest);
done:
    if (src != INVALID_HANDLE_VALUE) CloseHandle(src);
    if (!CloseHandle(dest)) ok = FALSE;
    if (ok) out->state = WRITTEN;
    else DeleteFileW(path);
    return ok;
}

static BOOL extract_zip(Restore *r, int fd, const char *prefix, const char *target)
{
    struct archive *zip = archive_read_new();
    if (!zip) return FALSE;
    BOOL ok = FALSE;
    if (archive_read_support_format_zip_seekable(zip) != ARCHIVE_OK ||
        archive_read_open_fd(zip, fd, sizeof r->buffer) != ARCHIVE_OK) goto done;
    struct archive_entry *entry;
    int status;
    while ((status = archive_read_next_header(zip, &entry)) == ARCHIVE_OK) {
        const char *name = archive_entry_pathname(entry);
        if (!name || strncmp(name, prefix, strlen(prefix)) ||
            archive_entry_filetype(entry) != AE_IFREG || archive_entry_is_encrypted(entry) ||
            archive_entry_hardlink(entry) || archive_entry_symlink(entry)) goto done;
        name += strlen(prefix);
        char relative[MAX_PATH];
        if (strlen(target) + strlen(name) >= sizeof relative) goto done;
        strcpy(relative, target);
        strcat(relative, name);
        File *out = lookup(r, relative);
        if (!out || out->state != EXPECTED || archive_entry_size(entry) != out->size) goto done;
        if (out->requested) {
            if (!write_file(r, out, zip, NULL)) goto done;
        } else {
            if (archive_read_data_skip(zip) != ARCHIVE_OK) goto done;
            out->state = RETAINED;
        }
    }
    ok = status == ARCHIVE_EOF;
done:
    return archive_read_free(zip) == ARCHIVE_OK && ok;
}

#ifdef DEVCPP_BENCHMARK_PARALLEL_RESTORE
typedef struct {
    Restore reader;
    int fd;
    BOOL ok;
} X64Work;

static void CALLBACK extract_x64(PTP_CALLBACK_INSTANCE instance, void *context, PTP_WORK work)
{
    (void)instance;
    (void)work;
    X64Work *job = context;
    job->ok = extract_zip(&job->reader, job->fd, "mingw64/", "ucrt/x64/");
}

/* The sorted names are immutable. Each reader can change only rows in its
   own architecture subtree. Copies across subtrees wait for both readers. */
static int extract_parallel(Restore *r, int x86, int x64)
{
    X64Work *job = calloc(1, sizeof *job);
    if (!job) return WINLIBS_INIT_ERROR;
    job->reader.root = r->root;
    job->reader.files = r->files;
    job->reader.count = r->count;
    job->fd = x64;
    int result = WINLIBS_INIT_ERROR;
    if (!BCRYPT_SUCCESS(BCryptCreateHash(r->provider, &job->reader.hash, NULL, 0, NULL, 0,
                                        BCRYPT_HASH_REUSABLE_FLAG))) goto done;
    PTP_WORK work = CreateThreadpoolWork(extract_x64, job, NULL);
    if (!work) goto done;
    SubmitThreadpoolWork(work);
    BOOL ok = extract_zip(r, x86, "mingw32/", "ucrt/x86/");
    /* Even on failure, join before closing inputs, rolling back or unloading. */
    WaitForThreadpoolWorkCallbacks(work, FALSE);
    CloseThreadpoolWork(work);
    result = !ok ? WINLIBS_X86_ERROR : !job->ok ? WINLIBS_X64_ERROR : WINLIBS_RESTORED;
done:
    if (job->reader.hash) BCryptDestroyHash(job->reader.hash);
    free(job);
    return result;
}
#endif

static BOOL copies(Restore *r, char *map)
{
    const char prefix[] = "toolchains/winlibs/";
    while (*map) {
        char *src = field(&map, '\t');
        char *dst = field(&map, '\n');
        if (!src || !dst || strncmp(src, prefix, sizeof prefix - 1) ||
            strncmp(dst, prefix, sizeof prefix - 1)) return FALSE;
        File *from = lookup(r, src + sizeof prefix - 1);
        File *out = lookup(r, dst + sizeof prefix - 1);
        if (!from || (from->state != WRITTEN && from->state != RETAINED) ||
            !out || out->state != EXPECTED ||
            from->size != out->size || memcmp(from->digest, out->digest, 32)) return FALSE;
        if (out->requested) {
            WCHAR path[MAX_PATH];
            filename(r, from, path);
            if (!parents(path, wcslen(r->root), FALSE) || !write_file(r, out, NULL, path)) return FALSE;
        }
        out->state = MAPPED;
    }
    for (size_t i = 0; i < r->count; ++i)
        if (r->files[i].state == EXPECTED) return FALSE;
    return TRUE;
}

static BOOL install_extras(Restore *r, const WCHAR *source)
{
    for (size_t i = 0; i < r->count; ++i) {
        File *out = r->files + i;
        if (out->extra && out->requested) {
            WCHAR path[MAX_PATH];
            if (wcslen(source) + 1 + wcslen(out->extra) >= MAX_PATH) return FALSE;
            wcscpy(path, source);
            wcscat(path, L"\\");
            wcscat(path, out->extra);
            if (!write_file(r, out, NULL, path)) return FALSE;
        }
    }
    return TRUE;
}

/* Roll back only files this call created. Never remove pre-existing directories. */
static void cleanup(Restore *r)
{
    WCHAR path[MAX_PATH];
    for (size_t i = 0; i < r->count; ++i) {
        File *f = r->files + i;
        filename(r, f, path);
        if (!parents(path, wcslen(r->root), FALSE)) continue;
        if (f->state == WRITTEN || (f->state == MAPPED && f->requested)) DeleteFileW(path);
        if (!r->created) continue;
        WCHAR *p;
        while ((p = wcsrchr(path, L'\\')) > path + wcslen(r->root)) {
            *p = 0;
            if (!RemoveDirectoryW(path)) break;
        }
    }
}

static int restore(const WCHAR *source, const WCHAR *root,
    const char *index_sha, const char *x86_sha, const char *x64_sha, const char *map_sha,
    const BYTE *pending, size_t rows, BOOL existing)
{
    if (!source || !*source || !root || !*root) return WINLIBS_INIT_ERROR;
    Restore *r = calloc(1, sizeof(Restore));
    char *index = NULL, *map = NULL;
    int x86 = -1, x64 = -1, result = WINLIBS_INIT_ERROR;
    if (!r) return WINLIBS_INIT_ERROR;
    r->root = root;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&r->provider, BCRYPT_SHA256_ALGORITHM, NULL, 0)) ||
        !BCRYPT_SUCCESS(BCryptCreateHash(r->provider, &r->hash, NULL, 0, NULL, 0,
                                       BCRYPT_HASH_REUSABLE_FLAG))) goto done;
    result = WINLIBS_INVALID_INDEX;
    if (pinned(r, source, L"ToolchainRepair.dat", index_sha, &index) < 0 ||
        !inventory(r, index, pending, rows)) goto done;
    result = WINLIBS_INVALID_INPUT;
    if (pinned(r, source, L"copies.tsv", map_sha, &map) < 0 ||
        (x86 = pinned(r, source, L"x86.zip", x86_sha, NULL)) < 0 ||
        (x64 = pinned(r, source, L"x64.zip", x64_sha, NULL)) < 0) goto done;
    result = WINLIBS_INVALID_ROOT;
    if (!prepare_root(r, existing)) goto done;
#ifdef DEVCPP_BENCHMARK_PARALLEL_RESTORE
    /* Create the only shared parent before either reader starts. Keep
       selective repairs on the normal path, even for a missing root. */
    WCHAR shared[MAX_PATH];
    BOOL made_shared = FALSE;
    if (!existing) {
        if (wcslen(root) + 5 < MAX_PATH) {
            wcscpy(shared, root);
            wcscat(shared, L"\\ucrt");
            made_shared = CreateDirectoryW(shared, NULL);
        }
        if (made_shared) result = extract_parallel(r, x86, x64);
    } else
#endif
    {
        if (!extract_zip(r, x86, "mingw32/", "ucrt/x86/")) result = WINLIBS_X86_ERROR;
        else if (!extract_zip(r, x64, "mingw64/", "ucrt/x64/")) result = WINLIBS_X64_ERROR;
        else result = WINLIBS_RESTORED;
    }
    if (result == WINLIBS_RESTORED && (!copies(r, map) || (pending && !install_extras(r, source))))
        result = WINLIBS_COPY_ERROR;
    if (result != WINLIBS_RESTORED) {
        cleanup(r);
#ifdef DEVCPP_BENCHMARK_PARALLEL_RESTORE
        if (made_shared) RemoveDirectoryW(shared);
#endif
        if (r->created) RemoveDirectoryW(r->root);
    }
done:
    if (x86 >= 0) _close(x86);
    if (x64 >= 0) _close(x64);
    if (r->hash) BCryptDestroyHash(r->hash);
    if (r->provider) BCryptCloseAlgorithmProvider(r->provider, 0);
    free(r->files);
    free(r);
    free(index);
    free(map);
    return result;
}

__declspec(dllexport) RestoreWinLibsProc RestoreWinLibs;
int WINAPI RestoreWinLibs(const WCHAR *source, const WCHAR *root,
    const char *index_sha, const char *x86_sha, const char *x64_sha, const char *map_sha)
{
    return restore(source, root, index_sha, x86_sha, x64_sha, map_sha, NULL, 0, FALSE);
}

__declspec(dllexport) InstallWinLibsProc InstallWinLibs;
int WINAPI InstallWinLibs(const WCHAR *source, const WCHAR *root,
    const char *index_sha, const char *x86_sha, const char *x64_sha, const char *map_sha,
    const BYTE *pending, size_t rows, BOOL existing)
{
    if (!pending) return WINLIBS_INVALID_INDEX;
    return restore(source, root, index_sha, x86_sha, x64_sha, map_sha, pending, rows, existing);
}
