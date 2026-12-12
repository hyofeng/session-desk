#include "CSessionStream.h"
#include <yaml.h>

int sd_read_yaml(const void *bytes, size_t length, void *context, sd_yaml_field on_field) {
    yaml_parser_t parser;
    yaml_document_t doc;
    if (!bytes || !length || !yaml_parser_initialize(&parser)) return 0;
    yaml_parser_set_input_string(&parser, bytes, length);
    int parsed = yaml_parser_load(&parser, &doc);
    yaml_parser_delete(&parser);
    if (!parsed) return 0;
    yaml_node_t *root = yaml_document_get_root_node(&doc);
    int mapping = root && root->type == YAML_MAPPING_NODE;
    if (mapping) {
        for (yaml_node_pair_t *pair = root->data.mapping.pairs.start;
             pair < root->data.mapping.pairs.top; ++pair) {
            const yaml_node_t *key = yaml_document_get_node(&doc, pair->key);
            const yaml_node_t *value = yaml_document_get_node(&doc, pair->value);
            if (key && value && key->type == YAML_SCALAR_NODE && value->type == YAML_SCALAR_NODE)
                on_field(context, (const char *)key->data.scalar.value, (const char *)value->data.scalar.value);
        }
    }
    yaml_document_delete(&doc);
    return mapping;
}
