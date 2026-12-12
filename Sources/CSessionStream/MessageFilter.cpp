#include "CSessionStream.h"

#include <simdjson.h>
using namespace simdjson;

extern "C" int sd_contains(const char *bytes, size_t length, const char *needle, size_t needle_length) {
    return std::string_view(bytes, length).find(std::string_view(needle, needle_length)) != std::string_view::npos;
}

extern "C" void *sd_filter_create() {
    return new (std::nothrow) dom::parser();
}

extern "C" void sd_filter_destroy(void *handle) {
    delete static_cast<dom::parser *>(handle);
}

static bool isMessage(dom::element row) {
    // 只排除确定没有可见文本的记录。旧版顶层 role 和异常行交给 Swift 解析。
    std::string_view kind;
    if (!row["role"].error() || row["type"].get(kind)) return true;
    if (kind == "response_item" || kind == "event_msg") {
        const auto payload = row["payload"];
        std::string_view type;
        if (payload["type"].get(type)) return false;
        if (kind == "event_msg") return type == "user_message" || type == "agent_message";
        std::string_view role;
        return type == "message" && !payload["role"].get(role) && (role == "user" || role == "assistant");
    }
    if (kind != "user" && kind != "assistant") return false;
    dom::array parts;
    if (row["message"]["content"].get(parts)) return true;
    for (dom::element part : parts) {
        std::string_view type;
        if (!part["type"].get(type) && (type == "text" || type == "image")) return true;
    }
    return false;
}

extern "C" int sd_filter_keep(void *handle, const char *bytes, size_t length) {
    dom::element row;
    auto *parser = static_cast<dom::parser *>(handle);
    return parser->parse(bytes, length).get(row) || isMessage(row);
}
