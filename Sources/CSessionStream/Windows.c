#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <bcrypt.h>
#include <share.h>
#include <stdlib.h>
#include "CSessionStream.h"

// 文件名跨 Swift/C 边界一律为 UTF-8，Win32 文件操作使用 UTF-16。
static wchar_t *wide_path(const char *path) {
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    if (!length) return NULL;
    wchar_t *result = calloc((size_t)length, sizeof(wchar_t));
    if (!result) return NULL;
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, result, length)) {
        free(result);
        return NULL;
    }
    return result;
}

FILE *sd_windows_open(const char *path) {
    wchar_t *name = wide_path(path);
    if (!name) return NULL;
    FILE *file = _wfsopen(name, L"rb", _SH_DENYNO);
    free(name);
    return file;
}

static HANDLE open_existing(const char *path, DWORD access, DWORD sharing) {
    wchar_t *name = wide_path(path);
    if (!name) {
        SetLastError(ERROR_INVALID_NAME);
        return INVALID_HANDLE_VALUE;
    }
    HANDLE file = CreateFileW(name, access, sharing, NULL, OPEN_EXISTING,
                              FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    DWORD error = GetLastError();
    free(name);
    SetLastError(error);
    return file;
}

static int64_t unix_ns(LARGE_INTEGER instant) {
    return (instant.QuadPart - INT64_C(116444736000000000)) * 100;
}

int sd_windows_stamp(const char *path, SDWindowsStamp *stamp) {
    HANDLE file = open_existing(path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE);
    if (file == INVALID_HANDLE_VALUE) {
        DWORD error = GetLastError();
        return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND ? 1 : -(int)error;
    }
    BY_HANDLE_FILE_INFORMATION info;
    FILE_BASIC_INFO basic;
    if (!GetFileInformationByHandle(file, &info) ||
        !GetFileInformationByHandleEx(file, FileBasicInfo, &basic, sizeof(basic))) {
        int error = (int)GetLastError();
        CloseHandle(file);
        return -error;
    }
    CloseHandle(file);
    stamp->volume = info.dwVolumeSerialNumber;
    stamp->index = ((uint64_t)info.nFileIndexHigh << 32) | info.nFileIndexLow;
    stamp->size = ((uint64_t)info.nFileSizeHigh << 32) | info.nFileSizeLow;
    stamp->modified = unix_ns(basic.LastWriteTime);
    stamp->changed = unix_ns(basic.ChangeTime);
    // 不跟随目录联接、符号链接等重解析点。
    stamp->kind = (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) ? 3 :
                  (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 2 : 1;
    return 0;
}

int sd_windows_busy(const char *path) {
    // 只请求属性信息的句柄不会触发 Windows 的内容共享检查。请求实际读取权，
    // 并且不共享写入或删除权限，已有写入者会导致 ERROR_SHARING_VIOLATION。
    HANDLE file = open_existing(path, GENERIC_READ, FILE_SHARE_READ);
    if (file == INVALID_HANDLE_VALUE) return (int)GetLastError();
    CloseHandle(file);
    return 0;
}

void *sd_windows_lock(const char *path) {
    HANDLE file = open_existing(path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_DELETE);
    if (file == INVALID_HANDLE_VALUE) return NULL;
    OVERLAPPED overlapped = {0};
    if (!LockFileEx(file, LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY, 0, MAXDWORD, MAXDWORD, &overlapped)) {
        CloseHandle(file);
        return NULL;
    }
    return file;
}

void sd_windows_unlock(void *file) {
    OVERLAPPED overlapped = {0};
    UnlockFileEx(file, 0, MAXDWORD, MAXDWORD, &overlapped);
    CloseHandle(file);
}

int sd_windows_replace(const char *temp, const char *dst) {
    wchar_t *source = wide_path(temp);
    wchar_t *target = wide_path(dst);
    int ok = source && target && ReplaceFileW(target, source, NULL, 0, NULL, NULL);
    free(source);
    free(target);
    return ok;
}

int sd_windows_hash(const char *bytes, size_t length, unsigned char *digest) {
    if (length > MAXDWORD) return 0;
    return BCRYPT_SUCCESS(BCryptHash(BCRYPT_SHA256_ALG_HANDLE, NULL, 0, (PUCHAR)bytes, (ULONG)length, digest, 32));
}
#endif
