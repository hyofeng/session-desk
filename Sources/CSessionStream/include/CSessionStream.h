#pragma once
#include <stdio.h>
#include <stdint.h>
#ifdef _WIN32
#include <sqlite3.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SDReader SDReader;
SDReader *sd_open(const char *path, int compressed, size_t limit);
const char *sd_next_line(SDReader *reader, size_t *length);
int sd_read_failed(const SDReader *reader);
void sd_close(SDReader *reader);
int sd_contains(const char *bytes, size_t length, const char *needle, size_t needle_length);
size_t sd_complete_frames(const void *data, size_t length);

#ifdef _WIN32
typedef struct {
    uint64_t volume, index;
    int64_t size, modified, changed;
    int kind;
} SDWindowsStamp;
FILE *sd_windows_open(const char *path);
int sd_windows_stamp(const char *path, SDWindowsStamp *stamp);
int sd_windows_busy(const char *path);
void *sd_windows_lock(const char *path);
void sd_windows_unlock(void *lock);
int sd_windows_replace(const char *temp, const char *dst);
int sd_windows_hash(const char *bytes, size_t length, unsigned char *digest);
#endif

// 每份文件复用一个解析器，不保留调用者传入的字节。
void *sd_filter_create(void);
void sd_filter_destroy(void *handle);
int sd_filter_keep(void *handle, const char *bytes, size_t length);

// 仅遍历 YAML 文档根映射中的标量，不展开嵌套对象或别名。
typedef void (*sd_yaml_field)(void *, const char *, const char *);
int sd_read_yaml(const void *bytes, size_t length, void *context, sd_yaml_field on_field);

#ifdef __cplusplus
}
#endif
