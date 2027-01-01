/* Disposable x86 test host for the actual DLL export. No NSIS or registry. */
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0a00
#include "../../installer/WinLibsArchive.h"
#include <stdio.h>
#include <stdlib.h>

int wmain(int argc, WCHAR **argv);

int wmain(int argc, WCHAR **argv)
{
    if (argc != 9) return 100;
    char sha[4][65];
    for (int i = 0; i < 4; ++i)
        if (wcstombs(sha[i], argv[i + 5], 65) != 64) return 101;

    /* Search only the staged WinLibs runtime directory and Windows for
       dependencies. Never look in the input, output or working directory. */
    if (!AddDllDirectory(argv[1])) return 102;
    HMODULE dll = LoadLibraryExW(argv[2], NULL,
        LOAD_LIBRARY_SEARCH_USER_DIRS | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!dll) {
        fprintf(stderr, "Cannot load WinLibsArchive.dll (Windows error %lu).\n", GetLastError());
        return 103;
    }
    RestoreWinLibsProc *restore = (RestoreWinLibsProc *)(void *)GetProcAddress(dll, "RestoreWinLibs");
    if (!restore) return 104;
    int status = restore(argv[3], argv[4], sha[0], sha[1], sha[2], sha[3]);
    FreeLibrary(dll);
    printf("%d\n", status);
    return 0;
}
