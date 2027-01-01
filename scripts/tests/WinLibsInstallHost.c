/* Exercise the same x86 scanner API as setup, without building an installer.
   Simulate NSIS moving at most one damaged fixture aside and rolling it back. */
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0a00
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

typedef void *(WINAPI Scan)(const WCHAR *, const WCHAR *, const char *, const char *,
                            int, BOOL, int *, int *);
typedef BOOL (WINAPI Damaged)(void *, int, WCHAR *);
typedef int (WINAPI Restore)(void *, const WCHAR *);
typedef BOOL (WINAPI Verify)(void *);
typedef void (WINAPI Release)(void *);

int wmain(int argc, WCHAR **argv)
{
    if (argc != 8) return 1;
    HMODULE scanner = LoadLibraryExW(argv[1], NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!scanner) return 2;
    Scan *scan = (Scan *)(void *)GetProcAddress(scanner, "ScanBundle");
    Damaged *damaged = (Damaged *)(void *)GetProcAddress(scanner, "DamagedPath");
    Restore *restore = (Restore *)(void *)GetProcAddress(scanner, "RestoreCompiler");
    Verify *verify = (Verify *)(void *)GetProcAddress(scanner, "VerifyBundle");
    Release *release = (Release *)(void *)GetProcAddress(scanner, "FreePlan");
    if (!scan || !damaged || !restore || !verify || !release) return 3;
    WCHAR index[MAX_PATH], path[MAX_PATH];
    char digest[65], header[512];
    if (wcstombs(digest, argv[4], sizeof digest) != 64 ||
        swprintf(index, MAX_PATH, L"%ls\\ToolchainRepair.dat", argv[2]) < 0) return 4;
    FILE *file = _wfopen(index, L"rb");
    if (!file || !fgets(header, sizeof header, file) || fclose(file)) return 5;

    int pending = 0, corrupt = 0;
    void *plan = scan(argv[3], index, digest, header, _wtoi(argv[5]), _wtoi(argv[6]), &pending, &corrupt);
    if (!plan) return 6;
    if (corrupt > 1 || (corrupt && (!damaged(plan, 1, path) || !MoveFileW(path, argv[7])))) return 7;
    int result = pending ? restore(plan, argv[2]) : 0;
    if (result >= 0 && !verify(plan)) return 8;
    if (corrupt && !(result < 0 ? MoveFileExW(argv[7], path, MOVEFILE_REPLACE_EXISTING)
                                : DeleteFileW(argv[7]))) return 9;
    release(plan);
    if (!FreeLibrary(scanner)) return 10;
    printf("%d %d %d\n", pending, corrupt, result);
    return 0;
}
