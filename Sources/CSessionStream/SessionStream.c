#include "CSessionStream.h"
#include <errno.h>
#include <stdlib.h>
#include <stdint.h>
#include <zstd.h>
#include <zstd_errors.h>

typedef struct {
    FILE *file;
    ZSTD_DStream *stream;
    ZSTD_inBuffer input;
    size_t remaining;
    size_t input_left;
    unsigned char buffer[];
} Reader;

static int close_reader(void *cookie) {
    Reader *r = cookie;
    int status = fclose(r->file);
    ZSTD_freeDStream(r->stream);
    free(r);
    return status;
}

static int read_stream(void *cookie, char *bytes, int count) {
    Reader *r = cookie;
    ZSTD_outBuffer output = {bytes, (size_t)count, 0};
    while (!output.pos) {
        if (r->input.pos == r->input.size) {
            size_t size = ZSTD_DStreamInSize();
            if (size > r->input_left) size = r->input_left;
            size_t n = fread(r->buffer, 1, size, r->file);
            r->input_left -= n;
            if (n == 0) {
                if (!ferror(r->file) && r->remaining == 0) return 0;
                errno = EIO;
                return -1;
            }
            r->input = (ZSTD_inBuffer){r->buffer, n, 0};
        }
        r->remaining = ZSTD_decompressStream(r->stream, &output, &r->input);
        if (ZSTD_isError(r->remaining)) {
            errno = EIO;
            return -1;
        }
    }
    return (int)output.pos;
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

FILE *sd_open(const char *path, int compressed, size_t limit) {
    FILE *file = fopen(path, "rb");
    if (!file || !compressed) return file;
    Reader *r = calloc(1, sizeof(Reader) + ZSTD_DStreamInSize());
    if (!r) {
        fclose(file);
        return NULL;
    }
    r->file = file;
    r->stream = ZSTD_createDStream();
    r->remaining = 1;
    r->input_left = limit;
    if (!r->stream || ZSTD_isError(ZSTD_initDStream(r->stream))) {
        close_reader(r);
        errno = ENOMEM;
        return NULL;
    }
    FILE *reader = funopen(r, read_stream, NULL, NULL, close_reader);
    if (!reader) close_reader(r);
    else setvbuf(reader, NULL, _IOFBF, ZSTD_DStreamOutSize());
    return reader;
}
