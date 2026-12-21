/* Private Tier 1 experiment. All pointers expire on return from apply_ops.
   Id zero means no widget. Strings are NUL-terminated UTF-8. */
#pragma once
#include <stddef.h>
#include <stdint.h>

enum {
    ZV_ELEMENT = 1, ZV_TEXT, ZV_SET_TEXT, ZV_STRING, ZV_BOOLEAN, ZV_INTEGER,
    ZV_NULL, ZV_REMOVE_ATTRIBUTE, ZV_INSERT, ZV_REMOVE,
    ZV_DESTROY /* Q027 only. Drop the host reference permanently. */
};

typedef struct {
    uint32_t kind, node, parent, after;
    const char *name, *text;
    int32_t number;
} ZvOp;

typedef int (*ZvApplyOps)(void *ctx, const ZvOp *ops, size_t count);
typedef void (*ZvDispatch)(void *ctx, uint32_t node, const char *event, const char *value);

_Static_assert(offsetof(ZvOp, name) == 16, "unexpected pointer offset");
_Static_assert(offsetof(ZvOp, number) == 16 + 2 * sizeof(void *), "unexpected value offset");
_Static_assert(sizeof(ZvOp) == 16 + 3 * sizeof(void *), "unexpected op stride");
