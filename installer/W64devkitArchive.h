/* Private to ToolchainScan.c. The reader emits bytes, never filesystem
   operations. Every output name and size comes from the pinned repair index. */
static BOOL plain_directory(const WCHAR *path)
{
    return (GetFileAttributesW(path) & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
        == FILE_ATTRIBUTE_DIRECTORY;
}

static BOOL checked_parents(const WCHAR *name, size_t create_from)
{
    WCHAR path[MAX_PATH];
    DWORD len = GetFullPathNameW(name, MAX_PATH, path, NULL);
    if (len <= 3 || len >= MAX_PATH || path[1] != L':' || path[2] != L'\\' ||
        path[len - 1] == L'\\' || wcscmp(path, name)) return FALSE;
    for (DWORD i = 3; i < len; ++i) {
        if (path[i] != L'\\') continue;
        path[i] = 0;
        if (!plain_directory(path)) {
            if (i <= create_from || !CreateDirectoryW(path, NULL) || !plain_directory(path))
                return FALSE;
        }
        path[i] = L'\\';
    }
    return TRUE;
}

/* Do not allow additional codecs, DLLs or pre-existing list files beside
   the locked reader. The index itself was authenticated by ScanBundle. */
static BOOL private_reader_dir(const WCHAR *source)
{
    WCHAR pattern[MAX_PATH];
    if (wcslen(source) + 13 >= MAX_PATH || !checked_parents(source, MAX_PATH)) return FALSE;
    wcscpy(pattern, source);
    wcscat(pattern, L"\\*");
    WIN32_FIND_DATAW data;
    HANDLE search = FindFirstFileW(pattern, &data);
    if (search == INVALID_HANDLE_VALUE) return FALSE;
    BOOL ok = TRUE;
    do {
        const WCHAR *name = data.cFileName;
        if (!wcscmp(name, L".") || !wcscmp(name, L"..") || !wcscmp(name, L"ToolchainRepair.dat"))
            continue;
        size_t i = 0;
        while (i < ARRAYSIZE(images) && wcscmp(name, images[i].name)) ++i;
        if (i == ARRAYSIZE(images)) { ok = FALSE; break; }
    } while (FindNextFileW(search, &data));
    ok = ok && GetLastError() == ERROR_NO_MORE_FILES;
    FindClose(search);
    return ok;
}

static BOOL select_members(const Plan *plan, HANDLE list)
{
    if ((size_t)plan->count != ARRAYSIZE(archive_order)) return FALSE;
    size_t start = wcslen(plan->root) + 1;
    for (int i = 0; i < plan->count; ++i) {
        const Entry *entry = plan->requested[i];
        if (!entry) continue;
        char line[MAX_PATH + 16] = "w64devkit\\";
        DWORD len = sizeof("w64devkit\\") - 1, wrote;
        for (const WCHAR *p = entry->path + start; *p; ++p) {
            if (*p < 32 || *p >= 127) return FALSE;
            line[len++] = (char)*p;
        }
        line[len++] = '\n';
        if (!WriteFile(list, line, len, &wrote, NULL) || wrote != len) return FALSE;
    }
    return TRUE;
}

/* Limit inheritance to the pipe and NUL, including in an elevated setup.
   All arguments are fixed. The private directory is the child's working
   directory and the verified, absolute 7z.exe path is its only program. */
static HANDLE start_reader(const WCHAR *reader, const WCHAR *source, HANDLE *stream)
{
    SECURITY_ATTRIBUTES sa = { sizeof(sa), NULL, TRUE };
    HANDLE output = NULL, process = NULL;
    HANDLE sink = CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
    if (sink == INVALID_HANDLE_VALUE) return NULL;
    STARTUPINFOEXW info = {0};
    SIZE_T bytes = 0;
    BOOL initialized = FALSE;
    if (!CreatePipe(stream, &output, &sa, 128 * 1024) ||
        !SetHandleInformation(*stream, HANDLE_FLAG_INHERIT, 0)) goto done;
    HANDLE handles[] = { output, sink };
    InitializeProcThreadAttributeList(NULL, 1, 0, &bytes);
    info.lpAttributeList = malloc(bytes);
    if (!info.lpAttributeList || !InitializeProcThreadAttributeList(info.lpAttributeList, 1, 0, &bytes))
        goto done;
    initialized = TRUE;
    if (!UpdateProcThreadAttribute(info.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                   handles, sizeof handles, NULL, NULL)) goto done;
    info.StartupInfo.cb = sizeof info;
    info.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    info.StartupInfo.hStdInput = info.StartupInfo.hStdError = sink;
    info.StartupInfo.hStdOutput = output;
    WCHAR args[] = L"7z.exe x -t7z -so -bd -bsp0 -bse0 -scsUTF-8 -spd -i@pending.txt -- w64devkit.7z";
    PROCESS_INFORMATION pi;
    if (CreateProcessW(reader, args, NULL, NULL, TRUE, CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT,
                       NULL, source, &info.StartupInfo, &pi)) {
        CloseHandle(pi.hThread);
        process = pi.hProcess;
    }
done:
    if (initialized) DeleteProcThreadAttributeList(info.lpAttributeList);
    free(info.lpAttributeList);
    if (output) CloseHandle(output);
    CloseHandle(sink);
    return process;
}

static BOOL receive_member(Plan *plan, const Entry *entry, HANDLE stream)
{
    if (!checked_parents(entry->path, wcslen(plan->root))) return FALSE;
    HANDLE file = CreateFileW(entry->path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return FALSE;
    BOOL ok = FALSE;
    BYTE digest[32];
    for (DWORD left = entry->size; left;) {
        DWORD got, written;
        if (!ReadFile(stream, plan->buffer, min(left, sizeof plan->buffer), &got, NULL) || !got ||
            !BCRYPT_SUCCESS(BCryptHashData(plan->hash, plan->buffer, got, 0)) ||
            !WriteFile(file, plan->buffer, got, &written, NULL) || written != got) goto done;
        left -= got;
    }
    ok = BCRYPT_SUCCESS(BCryptFinishHash(plan->hash, digest, sizeof digest, 0)) &&
         !memcmp(digest, entry->hash, sizeof digest);
done:
    if (!CloseHandle(file)) ok = FALSE;
    if (!ok) DeleteFileW(entry->path);
    return ok;
}

static int restore_w64devkit(Plan *plan, const WCHAR *source, const WCHAR *reader)
{
    if (!private_reader_dir(source) || !checked_parents(plan->root, MAX_PATH)) return -3;
    WCHAR path[MAX_PATH];
    wcscpy(path, source);
    wcscat(path, L"\\pending.txt");
    HANDLE list = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (list == INVALID_HANDLE_VALUE) return -3;
    BOOL selected = select_members(plan, list);
    HANDLE process = NULL, stream = NULL;
    BOOL created = FALSE, ok = FALSE;
    size_t i = 0;
    if (!CloseHandle(list) || !selected) goto done;
    created = CreateDirectoryW(plan->root, NULL);
    if ((!created && (!plan->existing || GetLastError() != ERROR_ALREADY_EXISTS)) ||
        !plain_directory(plan->root)) goto done;
    process = start_reader(reader, source, &stream);
    if (!process) goto done;
    for (; i < ARRAYSIZE(archive_order); ++i) {
        Entry *entry = plan->requested[archive_order[i]];
        if (entry && !receive_member(plan, entry, stream)) goto done;
    }
    BYTE extra;
    DWORD got, code;
    ok = !ReadFile(stream, &extra, 1, &got, NULL) && GetLastError() == ERROR_BROKEN_PIPE &&
         WaitForSingleObject(process, 30000) == WAIT_OBJECT_0 &&
         GetExitCodeProcess(process, &code) && code == 0;
done:
    if (stream) CloseHandle(stream);
    if (process) {
        if (!ok && WaitForSingleObject(process, 0) == WAIT_TIMEOUT) {
            TerminateProcess(process, 1);
            WaitForSingleObject(process, 5000);
        }
        CloseHandle(process);
    }
    DeleteFileW(path);
    if (ok) return 1;
    /* Remove only files created by this call. NSIS restores the originals. */
    size_t complete = i;
    if (created && i < ARRAYSIZE(archive_order)) ++i; /* May have made parents for a failed write. */
    while (i) {
        Entry *entry = plan->requested[archive_order[--i]];
        if (!entry || !checked_parents(entry->path, MAX_PATH)) continue;
        if (i < complete) DeleteFileW(entry->path);
        if (created) {
            wcscpy(path, entry->path);
            WCHAR *p;
            while ((p = wcsrchr(path, L'\\')) > path + wcslen(plan->root)) {
                *p = 0;
                if (!RemoveDirectoryW(path)) break;
            }
        }
    }
    if (created) RemoveDirectoryW(plan->root);
    return -4;
}
