#include "CSessionStream.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <zstd.h>
#include <zstd_errors.h>

// 同一读取器处理普通与压缩 JSONL。行指针只在下次读取前有效。
struct SDReader {
    FILE *file;
    ZSTD_DStream *stream;
    ZSTD_inBuffer input;
    size_t remaining, input_left;
    unsigned char *compressed;
    unsigned char *buffer;
    size_t position, length, capacity;
    char *line;
    size_t line_capacity;
    int failed;
};

void sd_close(SDReader *reader) {
    if (!reader) return;
    if (reader->file) fclose(reader->file);
    ZSTD_freeDStream(reader->stream);
    free(reader->compressed);
    free(reader->buffer);
    free(reader->line);
    free(reader);
}

static int refill(SDReader *reader) {
    reader->position = 0;
    reader->length = 0;
    if (!reader->stream) {
        reader->length = fread(reader->buffer, 1, reader->capacity, reader->file);
        reader->failed = ferror(reader->file) != 0;
        return reader->length != 0;
    }
    ZSTD_outBuffer out = {reader->buffer, reader->capacity, 0};
    while (out.pos == 0) {
        if (reader->input.pos == reader->input.size) {
            size_t requested = ZSTD_DStreamInSize();
            if (requested > reader->input_left) requested = reader->input_left;
            size_t n = fread(reader->compressed, 1, requested, reader->file);
            if (!n) {
                reader->failed = ferror(reader->file) || reader->remaining != 0;
                return 0;
            }
            reader->input_left -= n;
            reader->input = (ZSTD_inBuffer){reader->compressed, n, 0};
        }
        reader->remaining = ZSTD_decompressStream(reader->stream, &out, &reader->input);
        if (ZSTD_isError(reader->remaining)) {
            reader->failed = 1;
            return 0;
        }
    }
    reader->length = out.pos;
    return 1;
}

int sd_read_failed(const SDReader *reader) { return reader->failed; }

const char *sd_next_line(SDReader *reader, size_t *length) {
    *length = 0;
    for (;;) {
        if (reader->position == reader->length && !refill(reader)) {
            return *length && !reader->failed ? reader->line : NULL;
        }
        const unsigned char *start = reader->buffer + reader->position;
        size_t size = reader->length - reader->position;
        const unsigned char *newline = memchr(start, '\n', size);
        if (newline) size = (size_t)(newline - start) + 1;
        reader->position += size;
        if (newline && !*length) {
            *length = size;
            return (const char *)start;
        }
        if (size > SIZE_MAX - *length) { reader->failed = 1; return NULL; }
        size_t needed = *length + size;
        if (needed > reader->line_capacity) {
            size_t capacity = needed > SIZE_MAX / 2 ? needed : needed * 2;
            char *line = realloc(reader->line, capacity);
            if (!line) { reader->failed = 1; return NULL; }
            reader->line = line;
            reader->line_capacity = capacity;
        }
        memcpy(reader->line + *length, start, size);
        *length = needed;
        if (newline) return reader->line;
    }
}

// DeepSeek 逐帧追加，只把完整的帧交给流式读取器。无效帧不能按空历史处理。
size_t sd_complete_frames(const void *data, size_t length) {
    size_t offset = 0;
    while (offset < length) {
        size_t frame = ZSTD_findFrameCompressedSize((const unsigned char *)data + offset, length - offset);
        if (ZSTD_isError(frame)) {
            if (ZSTD_getErrorCode(frame) == ZSTD_error_srcSize_wrong) break;
            return SIZE_MAX;
        }
        if (!frame || frame > length - offset) return SIZE_MAX;
        offset += frame;
    }
    return offset;
}

SDReader *sd_open(const char *path, int compressed, size_t limit) {
    SDReader *reader = calloc(1, sizeof(SDReader));
    if (!reader) return NULL;
#ifdef _WIN32
    reader->file = sd_windows_open(path);
#else
    reader->file = fopen(path, "rb");
#endif
    if (!reader->file) goto error;
    reader->capacity = compressed ? ZSTD_DStreamOutSize() : 65536;
    reader->buffer = malloc(reader->capacity);
    if (!reader->buffer) goto error;
    if (compressed) {
        reader->compressed = malloc(ZSTD_DStreamInSize());
        reader->stream = ZSTD_createDStream();
        reader->remaining = 1;
        reader->input_left = limit;
        if (!reader->compressed || !reader->stream || ZSTD_isError(ZSTD_initDStream(reader->stream))) goto error;
    }
    return reader;
error:
    sd_close(reader);
    return NULL;
}
