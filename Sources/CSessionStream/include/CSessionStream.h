#pragma once
#include <stdio.h>

#ifdef __cplusplus
extern "C" {
#endif

// 普通和 zstd 压缩的记录都通过 fgetln 逐行读取。调用方用 fclose 释放资源。
FILE *sd_open(const char *path, int compressed, size_t limit);
size_t sd_complete_frames(const void *data, size_t length);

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
