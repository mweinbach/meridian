#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <fcntl.h>
#include <io.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include "CWindowsFiles.h"

// Keep reading this generation even if another bake replaces its directory entry.
int32_t meridian_open_cache_reader(const uint16_t *path) {
    HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return -1;
    int fd = _open_osfhandle((intptr_t)file, _O_RDONLY | _O_BINARY);
    if (fd < 0) CloseHandle(file);
    return fd;
}

uint32_t meridian_install_file(const uint16_t *source, const uint16_t *target) {
    if (MoveFileExW(source, target, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) return ERROR_SUCCESS;
    DWORD error = GetLastError();
    if (error != ERROR_ACCESS_DENIED && error != ERROR_SHARING_VIOLATION) return error;

    // MoveFileExW cannot replace an open destination even when readers share
    // delete access. A POSIX rename lets those handles retain the old file.
    HANDLE file = CreateFileW(source, DELETE | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD bytes = (DWORD)(wcslen(target) * sizeof(WCHAR));
    DWORD size = sizeof(FILE_RENAME_INFO) + bytes;
    FILE_RENAME_INFO *info = calloc(1, size);
    if (info) {
        info->Flags = FILE_RENAME_FLAG_REPLACE_IF_EXISTS | FILE_RENAME_FLAG_POSIX_SEMANTICS;
        info->FileNameLength = bytes;
        memcpy(info->FileName, target, bytes);
        error = FlushFileBuffers(file) && SetFileInformationByHandle(file, FileRenameInfoEx, info, size)
            ? ERROR_SUCCESS : GetLastError();
        free(info);
    } else {
        error = ERROR_OUTOFMEMORY;
    }
    CloseHandle(file);
    return error;
}
#endif
